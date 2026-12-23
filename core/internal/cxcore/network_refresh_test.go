package cxcore

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"clashx/core/internal/netrefresh"

	"github.com/metacubex/mihomo/constant"
	"golang.org/x/net/websocket"
)

func TestNetworkChangeRunsHookAndPushesEvent(t *testing.T) {
	home := t.TempDir()
	constant.SetHomeDir(home)
	constant.SetConfig(filepath.Join(home, "runtime.yaml"))
	mixedPort := freePort(t)
	ctrlPort := freePort(t, mixedPort)
	ctrlAddr := fmt.Sprintf("127.0.0.1:%d", ctrlPort)
	data := []byte(subscriptionSnapshot + fmt.Sprintf("mixed-port: %d\nallow-lan: false\nrules:\n  - MATCH,DIRECT\n", mixedPort))
	cfg, err := ParseMobileConfig(data, ctrlAddr, "test-secret", 0)
	if err != nil {
		t.Fatal(err)
	}
	hooks := make(chan struct{}, 4)
	if err := ApplyMobileConfig(cfg, func() {
		select {
		case hooks <- struct{}{}:
		default:
		}
	}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(StopAll)
	waitVersion(t, ctrlPort, "test-secret")
	base := "http://" + ctrlAddr + "/cx/v1/"
	_, snapshot := controlRequest(t, "GET", base+"snapshot", "test-secret", nil)
	var view runtimeSnapshot
	if json.Unmarshal(snapshot, &view) != nil || view.Host != "android" || view.MixedPort != mixedPort {
		t.Fatalf("unexpected mobile snapshot: %s", snapshot)
	}
	if resp, _ := controlRequest(t, "PUT", base+"runtime", "test-secret", []byte("{}")); resp.StatusCode != 403 {
		t.Fatalf("desktop command on mobile: %s", resp.Status)
	}
	NotifyNetworkChanged("before-socket")
	<-hooks
	stream, err := websocket.Dial(
		fmt.Sprintf("ws://%s/cx/network?token=test-secret", ctrlAddr),
		"", "http://127.0.0.1/",
	)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.Close()
	_ = stream.SetDeadline(time.Now().Add(3 * time.Second))
	var initial netrefresh.Event
	if err := websocket.JSON.Receive(stream, &initial); err != nil {
		t.Fatal(err)
	}
	if initial.Revision != 1 {
		t.Fatalf("initial revision = %d, want 1", initial.Revision)
	}

	NotifyNetworkChanged("test")
	if err := websocket.JSON.Receive(stream, &initial); err != nil {
		t.Fatal(err)
	}
	if initial.Revision != 2 || initial.Reason != "test" {
		t.Fatalf("network event = %+v, want revision 2 reason test", initial)
	}
	select {
	case <-hooks:
	default:
		t.Fatal("network refresh hook was not called")
	}
	_, body := controlRequest(t, "GET", "http://"+ctrlAddr+"/cx/info", "test-secret", nil)
	var info infoResponse
	if err := json.Unmarshal(body, &info); err != nil {
		t.Fatal(err)
	}
	if info.App != "clashx" || info.MixedPort != mixedPort {
		t.Fatalf("info response = %+v", info)
	}
}
