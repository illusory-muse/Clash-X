package cxcore

import (
	"errors"
	"fmt"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
)

// ParseMobileConfig binds the controller and the current VpnService descriptor
// in memory, without writing it back to the reusable runtime file.
func ParseMobileConfig(data []byte, controller, secret string, fd int) (*config.Config, error) {
	if fd != 0 && fd <= 2 {
		return nil, fmt.Errorf("无效的 VPN 文件描述符: %d", fd)
	}
	raw, err := decodeRuntime(data)
	if err != nil {
		return nil, err
	}
	raw.Tun.FileDescriptor = 0
	if err := validateRuntime(raw, constant.Path.HomeDir()); err != nil {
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

// ApplyMobileConfig checks the listener after the synchronous apply. Mihomo
// logs TUN initialization errors and disables the listener without returning an error.
func ApplyMobileConfig(cfg *config.Config, networkHook func()) error {
	return startCore(cfg, true, networkHook, "", nil)
}

// ReloadMobileConfig runs only on the VpnService worker. The sole owner of
// the detached fd is the current listener; applying YAML must not close it.
func ReloadMobileConfig(name string) error {
	coreMu.Lock()
	defer coreMu.Unlock()
	ctrl := currentController
	if ctrl == nil || !ctrl.mobile {
		return errors.New("Android 内核尚未启动")
	}
	data, err := readConfigPath(name)
	if err != nil {
		return errors.New("无法读取待应用的配置")
	}
	active := ctrl.runtime.active
	tun := listener.LastTunConf
	cfg, err := ParseMobileConfig(data, active.Controller.ExternalController, active.Controller.Secret, tun.FileDescriptor)
	if err != nil {
		return errors.New("配置无效，已保留原配置")
	}
	if cfg.General.MixedPort != active.General.MixedPort {
		return errors.New("热更新不能更换当前代理端口")
	}
	// ReCreateTun compares its input against LastTunConf, not the options
	// normalized inside the running adapter. An exact match reuses the fd.
	cfg.General.Tun = tun
	if err := ctrl.runtime.replace(cfg, nil); err != nil {
		if errors.Is(err, errRestoreRuntime) {
			return errors.New("旧配置恢复失败，请重新连接内核")
		}
		return errors.New("配置或端口不可用，已保留原配置")
	}
	return nil
}
