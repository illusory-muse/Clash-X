package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"clashx/core/internal/cxcore"
	"clashx/core/internal/webhost"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
)

const defaultWebConfig = `mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver: [223.5.5.5, 119.29.29.29]
  nameserver: [https://doh.pub/dns-query, https://dns.alidns.com/dns-query]
proxy-groups:
  - name: 默认代理
    type: select
    proxies:
      - DIRECT
rules:
  - DOMAIN-SUFFIX,local,DIRECT
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - MATCH,DIRECT
`

func randomToken(byteLen int) string {
	buf := make([]byte, byteLen)
	if _, err := rand.Read(buf); err != nil {
		return fmt.Sprintf("%x", time.Now().UnixNano())
	}
	return hex.EncodeToString(buf)
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func isWebDir(dir string) bool {
	info, err := os.Stat(filepath.Join(dir, "index.html"))
	return err == nil && !info.IsDir()
}

func resolveWebDir(explicit string) (string, error) {
	if explicit != "" {
		abs, err := filepath.Abs(explicit)
		if err != nil {
			return "", err
		}
		if !isWebDir(abs) {
			return "", fmt.Errorf("Web 资源目录无效（缺少 index.html）: %s", abs)
		}
		return abs, nil
	}
	var roots []string
	if exe, err := os.Executable(); err == nil {
		roots = append(roots, filepath.Dir(exe))
	}
	if wd, err := os.Getwd(); err == nil {
		roots = append(roots, wd)
	}
	var candidates []string
	for _, root := range roots {
		candidates = append(candidates,
			filepath.Join(root, "web"),
			filepath.Join(root, "build", "web"),
			filepath.Join(root, "resources", "web"),
			filepath.Join(root, "..", "web"),
			filepath.Join(root, "..", "share", "clashx", "web"),
		)
	}
	for _, candidate := range candidates {
		if isWebDir(candidate) {
			if abs, err := filepath.Abs(candidate); err == nil {
				return abs, nil
			}
		}
	}
	return "", errors.New("未找到 Web 静态资源目录（需要 web/index.html）。请从发布包目录运行，或使用 --web-dir / 环境变量 CLASHX_WEB_DIR 指定 Flutter Web 构建目录（build/web）")
}

func waitCoreReady(coreAddr, secret string, timeout time.Duration) {
	client := &http.Client{Timeout: 500 * time.Millisecond}
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		req, err := http.NewRequest(http.MethodGet, "http://"+coreAddr+"/version", nil)
		if err == nil {
			req.Header.Set("Authorization", "Bearer "+secret)
			resp, reqErr := client.Do(req)
			if reqErr == nil {
				_ = resp.Body.Close()
				if resp.StatusCode == http.StatusOK {
					return
				}
			}
		}
		time.Sleep(60 * time.Millisecond)
	}
}

func runWeb(args []string) int {
	fs := flag.NewFlagSet("web", flag.ContinueOnError)
	listen := fs.String("listen", envOr("CLASHX_WEB_LISTEN", ":8080"), "Web listen address (env CLASHX_WEB_LISTEN)")
	homeFlag := fs.String("home", envOr("CLASHX_HOME", ""), "data directory (env CLASHX_HOME)")
	configFlag := fs.String("config", envOr("CLASHX_CONFIG", ""), "Mihomo config file (env CLASHX_CONFIG)")
	webDirFlag := fs.String("web-dir", envOr("CLASHX_WEB_DIR", ""), "Flutter web build directory (env CLASHX_WEB_DIR)")
	publicURL := fs.String("public-url", envOr("CLASHX_PUBLIC_URL", ""), "public base URL used in the login link (env CLASHX_PUBLIC_URL)")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	home := *homeFlag
	if home == "" {
		if dir, err := os.UserConfigDir(); err == nil {
			home = filepath.Join(dir, "ClashX")
		} else {
			home = filepath.Join(".", "clashx-data")
		}
	}
	absHome, err := filepath.Abs(home)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: invalid home directory: %v\n", err)
		return 2
	}
	if err := os.MkdirAll(absHome, 0o755); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot create home directory: %v\n", err)
		return 2
	}

	configPath := *configFlag
	if configPath == "" {
		configPath = filepath.Join(absHome, "config.yaml")
		if _, statErr := os.Stat(configPath); os.IsNotExist(statErr) {
			if writeErr := os.WriteFile(configPath, []byte(defaultWebConfig), 0o644); writeErr != nil {
				fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot write default config: %v\n", writeErr)
				return 2
			}
		}
	} else {
		absConfig, absErr := filepath.Abs(configPath)
		if absErr != nil {
			fmt.Fprintf(os.Stderr, "INIT_ERROR: invalid config path: %v\n", absErr)
			return 2
		}
		configPath = absConfig
		if _, statErr := os.Stat(configPath); statErr != nil {
			fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot read config: %v\n", statErr)
			return 2
		}
	}

	webDir, err := resolveWebDir(*webDirFlag)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: %v\n", err)
		return 2
	}

	loginSecret := strings.TrimSpace(os.Getenv("CLASHX_SECRET"))
	generatedSecret := false
	if loginSecret == "" {
		loginSecret = randomToken(16)
		generatedSecret = true
	}

	// Pick a free loopback port for the internal Mihomo controller.
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot allocate controller port: %v\n", err)
		return 2
	}
	corePort := probe.Addr().(*net.TCPAddr).Port
	_ = probe.Close()
	coreAddr := fmt.Sprintf("127.0.0.1:%d", corePort)
	coreSecret := randomToken(24)

	if err := cxcore.EnsureGeodata(absHome); err != nil {
		fmt.Fprintf(os.Stderr, "WARN: seed geodata failed: %v\n", err)
	}
	constant.SetHomeDir(absHome)
	constant.SetConfig(configPath)
	cxcore.RegisterRoutes()
	raw, err := os.ReadFile(configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot read config: %v\n", err)
		return 2
	}
	if err := hub.Parse(
		raw,
		hub.WithExternalController(coreAddr),
		hub.WithSecret(coreSecret),
	); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: %v\n", err)
		return 2
	}
	waitCoreReady(coreAddr, coreSecret, 6*time.Second)

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: Web 监听失败 (%s): %v\n", *listen, err)
		cxcore.Shutdown()
		return 2
	}
	handler := webhost.NewHandler(webhost.Options{
		WebDir:      webDir,
		CoreAddr:    coreAddr,
		CoreSecret:  coreSecret,
		LoginSecret: loginSecret,
	})
	server := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	go func() {
		if serveErr := server.Serve(ln); serveErr != nil && !errors.Is(serveErr, http.ErrServerClosed) {
			fmt.Fprintf(os.Stderr, "Web 服务错误: %v\n", serveErr)
		}
	}()

	port := ln.Addr().(*net.TCPAddr).Port
	baseURL := strings.TrimRight(*publicURL, "/")
	if baseURL == "" {
		host := ""
		if tcp, ok := ln.Addr().(*net.TCPAddr); ok && tcp.IP != nil && !tcp.IP.IsUnspecified() {
			host = tcp.IP.String()
		}
		if host == "" {
			host = "127.0.0.1"
			if ips := cxcore.LANIPs(); len(ips) > 0 {
				host = ips[0]
			}
		}
		baseURL = fmt.Sprintf("http://%s:%d", host, port)
	}

	fmt.Println()
	fmt.Println("============================================================")
	fmt.Println(" Clash-X Web 控制台已启动")
	fmt.Printf(" 监听地址   : %s\n", ln.Addr().String())
	fmt.Printf(" 配置目录   : %s\n", absHome)
	fmt.Printf(" 配置文件   : %s\n", configPath)
	fmt.Printf(" Web 资源   : %s\n", webDir)
	if generatedSecret {
		fmt.Println(" 登录密钥   : 未设置环境变量 CLASHX_SECRET，已自动生成随机密钥（重启后会变化）")
	} else {
		fmt.Println(" 登录密钥   : 来自环境变量 CLASHX_SECRET")
	}
	fmt.Printf(" 登录链接 (Login URL): %s\n", webhost.LoginURL(baseURL, loginSecret))
	if *publicURL == "" {
		fmt.Printf(" 本机链接   : %s\n", webhost.LoginURL(fmt.Sprintf("http://127.0.0.1:%d", port), loginSecret))
	}
	fmt.Println(" 打开登录链接会自动写入登录 Cookie，之后直接访问控制台即可")
	fmt.Println("============================================================")

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	<-sigCh

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	_ = server.Shutdown(ctx)
	cancel()
	cxcore.Shutdown()
	time.Sleep(100 * time.Millisecond)
	return 0
}
