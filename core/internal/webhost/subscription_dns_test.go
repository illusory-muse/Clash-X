package webhost

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestSubscriptionLookupPrefersRealPublicSystemAnswer(t *testing.T) {
	calledDOH := false
	lookup := &subscriptionLookup{
		system: func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("198.18.0.96")}, {IP: net.ParseIP("43.174.246.32")}}, nil
		},
		endpoints: []dohEndpoint{{
			base: "http://unused.invalid",
			client: &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
				calledDOH = true
				return nil, errors.New("unexpected DoH request")
			})},
		}},
	}
	ips, err := lookup.resolve(context.Background(), "edge.example.test")
	if err != nil {
		t.Fatal(err)
	}
	if len(ips) != 1 || ips[0].String() != "43.174.246.32" {
		t.Fatalf("resolved = %v", ips)
	}
	if calledDOH {
		t.Fatal("DoH should not run when the system resolver already returned a public address")
	}
}

func TestSubscriptionLookupFallsBackFromFakeIPToPublicDoH(t *testing.T) {
	var queries []string
	doh := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Accept") != "application/dns-json" {
			t.Errorf("Accept = %q", r.Header.Get("Accept"))
		}
		if r.URL.Query().Get("name") != "edge.example.test" {
			t.Errorf("name = %q", r.URL.Query().Get("name"))
		}
		qtype := r.URL.Query().Get("type")
		queries = append(queries, qtype)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"Status": 0,
			"Answer": []map[string]any{
				{"name": "edge.example.test.", "type": 5, "data": "cdn.example.test."},
				{"name": "cdn.example.test.", "type": 1, "data": "43.174.246.32"},
			},
		})
	}))
	defer doh.Close()
	lookup := &subscriptionLookup{
		system: func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("198.18.0.96")}}, nil
		},
		endpoints: []dohEndpoint{{base: doh.URL + "/resolve", client: doh.Client()}},
	}
	ips, err := lookup.resolve(context.Background(), "edge.example.test")
	if err != nil {
		t.Fatal(err)
	}
	if len(ips) != 1 || ips[0].String() != "43.174.246.32" {
		t.Fatalf("resolved = %v", ips)
	}
	if len(queries) != 2 || queries[0] != "A" || queries[1] != "AAAA" {
		t.Fatalf("DoH queries = %v", queries)
	}
}

func TestSubscriptionLookupDoesNotAllowPrivateEvenViaDoH(t *testing.T) {
	doh := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"Status": 0,
			"Answer": []map[string]any{
				{"name": "private.example.test.", "type": 1, "data": "192.168.1.1"},
				{"name": "private.example.test.", "type": 1, "data": "198.18.0.2"},
			},
		})
	}))
	defer doh.Close()
	lookup := &subscriptionLookup{
		system: func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP("198.18.0.96")}}, nil
		},
		endpoints: []dohEndpoint{{base: doh.URL, client: doh.Client()}},
	}
	if _, err := lookup.resolve(context.Background(), "private.example.test"); !errors.Is(err, errSubscriptionBlocked) {
		t.Fatalf("err = %v, want errSubscriptionBlocked", err)
	}
}

func TestSubscriptionLookupLiteralAddresses(t *testing.T) {
	lookup := &subscriptionLookup{
		system: func(context.Context, string) ([]net.IPAddr, error) {
			t.Fatal("literal address must not use DNS")
			return nil, nil
		},
	}
	ips, err := lookup.resolve(context.Background(), "43.174.246.32")
	if err != nil || len(ips) != 1 || ips[0].String() != "43.174.246.32" {
		t.Fatalf("public literal: ips=%v err=%v", ips, err)
	}
	for _, blocked := range []string{"127.0.0.1", "192.168.6.204", "198.18.0.96", "169.254.169.254"} {
		if _, err := lookup.resolve(context.Background(), blocked); !errors.Is(err, errSubscriptionBlocked) {
			t.Fatalf("literal %s: err=%v, want blocked", blocked, err)
		}
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

func TestPrivateAnswersNeverReachPublicDNS(t *testing.T) {
	for _, tc := range []struct{ name, ip string }{{"intranet.example", "192.168.0.22"}, {"office.example", "fd00::1"}, {"nas.local", "198.18.0.1"}, {"printer", "198.18.0.2"}, {"internal.host.lan.", "198.19.0.1"}} {
		lookup := &subscriptionLookup{system: func(context.Context, string) ([]net.IPAddr, error) {
			return []net.IPAddr{{IP: net.ParseIP(tc.ip)}}, nil
		}, endpoints: []dohEndpoint{{base: "https://unused.invalid", client: &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) { t.Fatal("private name leaked to DoH"); return nil, nil })}}}}
		if _, err := lookup.resolve(context.Background(), tc.name); !errors.Is(err, errSubscriptionBlocked) {
			t.Fatalf("private answer accepted for %s", tc.name)
		}
	}
}
