package cxcore

import (
	"fmt"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
	"go.yaml.in/yaml/v3"
)

// ParseMobileConfig binds the controller and the current VpnService descriptor
// in memory, without writing it back to the reusable runtime file.
func ParseMobileConfig(data []byte, controller, secret string, fd int) (*config.Config, error) {
	if fd != 0 && fd <= 2 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	var document yaml.Node
	if err := yaml.Unmarshal(data, &document); err != nil {
		return nil, err
	}
	if len(document.Content) != 1 || document.Content[0].Kind != yaml.MappingNode || len(document.Content[0].Content) == 0 {
		return nil, fmt.Errorf("运行时配置必须是非空 YAML 映射")
	}
	raw := config.DefaultRawConfig()
	if err := document.Decode(raw); err != nil {
		return nil, err
	}
	raw.ExternalController = controller
	raw.Secret = secret
	raw.Tun = config.DefaultRawConfig().Tun
	raw.Tun.Enable = fd != 0
	raw.Tun.FileDescriptor = fd
	// Android installs routes through VpnService, not netlink.
	raw.Tun.AutoRoute = false
	raw.Tun.AutoDetectInterface = false
	raw.Tun.Stack = constant.TunMixed
	raw.Tun.DNSHijack = []string{"any:53"}
	return config.ParseRawConfig(raw)
}

func checkMobileListeners(cfg *config.Config) error {
	if cfg.General.Tun.Enable && !listener.GetTunConf().Enable {
		return fmt.Errorf("VPN 启动失败：Mihomo 未能启动 TUN 监听")
	}
	if port := cfg.General.MixedPort; port > 0 && listener.GetPorts().MixedPort != port {
		return fmt.Errorf("代理端口 %d 未就绪", port)
	}
	return nil
}

// ApplyMobileConfig checks the listener after the synchronous apply. Mihomo
// logs TUN initialization errors and disables the listener without returning an error.
func ApplyMobileConfig(cfg *config.Config) error {
	return startCore(cfg, true)
}
