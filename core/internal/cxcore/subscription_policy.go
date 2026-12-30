package cxcore

import (
	"clashx/core/internal/policy"
)

func (s *WebProfiles) subscriptionPolicy() policy.Subscription {
	return policy.Subscription{
		AllowURL:  s.validURL,
		AllowFile: func(name string) bool { return safeProviderPath(s.home, name) },
	}
}
