package webhost

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"clashx/core/internal/cxcore"

	"github.com/metacubex/mihomo/constant"
	"go.yaml.in/yaml/v3"
)

const defaultWebConfig = `mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
find-process-mode: always
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver: [223.5.5.5, 119.29.29.29]
  nameserver: [https://doh.pub/dns-query, https://dns.alidns.com/dns-query]
tun:
  enable: true
  stack: mixed
  auto-route: true
  auto-detect-interface: true
  dns-hijack:
    - any:53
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

const defaultWebTunConfig = `tun:
  enable: true
  stack: mixed
  auto-route: true
  auto-detect-interface: true
  dns-hijack:
    - any:53
`

// ensureWebDefaults enables host TUN and process lookup when the configuration
// does not mention those keys. Explicit user values (including false/strict)
// are preserved. Existing generated configs from older releases gain the new
// defaults without rewriting the file on disk.
func ensureWebDefaults(raw []byte) []byte {
	var document yaml.Node
	if err := yaml.Unmarshal(raw, &document); err != nil ||
		len(document.Content) != 1 || document.Content[0].Kind != yaml.MappingNode {
		return raw
	}
	content := document.Content[0].Content
	present := make(map[string]bool, len(content)/2)
	for i := 0; i+1 < len(content); i += 2 {
		if content[i].Kind == yaml.ScalarNode {
			present[content[i].Value] = true
		}
	}
	missingTun := !present["tun"]
	missingProcess := !present["find-process-mode"]
	if !missingTun && !missingProcess {
		return raw
	}
	out := append([]byte(nil), raw...)
	if len(out) > 0 && out[len(out)-1] != '\n' {
		out = append(out, '\n')
	}
	if missingProcess {
		out = append(out, "\nfind-process-mode: always\n"...)
	}
	if missingTun {
		out = append(out, "\n"...)
		out = append(out, defaultWebTunConfig...)
	}
	return out
}

func randomToken(byteLen int) string {
	buf := make([]byte, byteLen)
	rand.Read(buf)
	return hex.EncodeToString(buf)
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

// Run serves an embedded Flutter build and the local core until shutdown.
func Run(args []string, files fs.FS) int {
	flags := flag.NewFlagSet("clashx-web", flag.ContinueOnError)
	listen := flags.String("listen", envOr("CLASHX_WEB_LISTEN", ":8080"), "Web listen address (env CLASHX_WEB_LISTEN)")
	homeFlag := flags.String("home", envOr("CLASHX_HOME", ""), "data directory (env CLASHX_HOME)")
	configFlag := flags.String("config", envOr("CLASHX_CONFIG", ""), "Mihomo config file (env CLASHX_CONFIG)")
	publicURL := flags.String("public-url", envOr("CLASHX_PUBLIC_URL", ""), "public base URL used in the login link (env CLASHX_PUBLIC_URL)")
	if err := flags.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	if flags.NArg() != 0 {
		flags.Usage()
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
	if err := os.MkdirAll(absHome, 0o700); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot create home directory: %v\n", err)
		return 2
	}

	configPath := *configFlag
	if configPath == "" {
		configPath = filepath.Join(absHome, "config.yaml")
		if _, statErr := os.Stat(configPath); os.IsNotExist(statErr) {
			if writeErr := os.WriteFile(configPath, []byte(defaultWebConfig), 0o600); writeErr != nil {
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
	raw, err := os.ReadFile(configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: cannot read config: %v\n", err)
		return 2
	}
	raw = ensureWebDefaults(raw)
	if err := cxcore.Start(raw, coreAddr, coreSecret); err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: %v\n", err)
		return 2
	}

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		fmt.Fprintf(os.Stderr, "INIT_ERROR: Web 监听失败 (%s): %v\n", *listen, err)
		cxcore.Shutdown()
		return 2
	}
	handler := newHandler(options{
		Files:       files,
		CoreAddr:    coreAddr,
		CoreSecret:  coreSecret,
		LoginSecret: loginSecret,
	})
	server := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	// Cancel upstream HTTP streams before Shutdown waits for their handlers.
	server.BaseContext = func(net.Listener) context.Context { return ctx }
	serveErr := make(chan error, 1)
	go func() { serveErr <- server.Serve(ln) }()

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
		baseURL = "http://" + net.JoinHostPort(host, fmt.Sprint(port))
	}

	fmt.Println()
	fmt.Println("============================================================")
	fmt.Println(" Clash-X Web 控制台已启动")
	fmt.Printf(" 监听地址   : %s\n", ln.Addr().String())
	fmt.Printf(" 配置目录   : %s\n", absHome)
	fmt.Printf(" 配置文件   : %s\n", configPath)
	if generatedSecret {
		fmt.Println(" 登录密钥   : 未设置环境变量 CLASHX_SECRET，已自动生成随机密钥（重启后会变化）")
	} else {
		fmt.Println(" 登录密钥   : 来自环境变量 CLASHX_SECRET")
	}
	fmt.Printf(" 登录链接 (Login URL): %s\n", loginURL(baseURL, loginSecret))
	if *publicURL == "" {
		fmt.Printf(" 本机链接   : %s\n", loginURL(fmt.Sprintf("http://127.0.0.1:%d", port), loginSecret))
	}
	fmt.Println(" 打开登录链接会自动写入登录 Cookie，之后直接访问控制台即可")
	fmt.Println("============================================================")

	defer cxcore.Shutdown()
	select {
	case err := <-serveErr:
		fmt.Fprintf(os.Stderr, "Web 服务错误: %v\n", err)
		return 1
	case <-ctx.Done():
		deadline, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		if err := server.Shutdown(deadline); err != nil {
			fmt.Fprintf(os.Stderr, "Web 服务关闭失败: %v\n", err)
			return 1
		}
		return 0
	}
}
