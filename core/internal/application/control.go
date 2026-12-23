package application

import (
	"errors"
	"regexp"
)

// The host serializes commands and snapshot reads using its runtime lock.
// Sequence is scoped to one engine session. It is not a catalog revision.
type Control struct {
	SessionID string   `json:"sessionId"`
	Sequence  uint64   `json:"sequence"`
	Last      *Receipt `json:"lastOperation,omitempty"`
}

type Receipt struct {
	ID      string `json:"id"`
	Outcome string `json:"outcome"`
}

type Command struct {
	SessionID string  `json:"sessionId"`
	Expected  *uint64 `json:"expectedSequence"`
	ID        string  `json:"id"`
	Payload   *string `json:"payload"`
	Mode      *string `json:"mode"`
}

var (
	ErrCommand  = errors.New("无效的运行命令")
	ErrStale    = errors.New("内核会话或运行版本已变化，请刷新后重试")
	operationID = regexp.MustCompile(`^[a-zA-Z0-9_-]{16,64}$`)
)

// Execute consumes a sequence even on rejection. A delayed retry cannot apply
// twice, and a client that lost the reply can read the exact outcome once.
// The engine adapter must report ErrRestore if it cannot confirm either state.
func (c *Control) Execute(cmd Command, apply func() error) error {
	if cmd.Expected == nil || !operationID.MatchString(cmd.ID) ||
		(cmd.Payload == nil) == (cmd.Mode == nil) ||
		cmd.Payload != nil && *cmd.Payload == "" {
		return ErrCommand
	}
	if cmd.SessionID != c.SessionID || *cmd.Expected != c.Sequence ||
		c.Last != nil && c.Last.ID == cmd.ID {
		return ErrStale
	}
	err := apply()
	c.Sequence++
	outcome := "applied"
	if errors.Is(err, ErrRestore) {
		outcome = "unknown"
	} else if err != nil {
		outcome = "rejected"
	}
	c.Last = &Receipt{ID: cmd.ID, Outcome: outcome}
	return err
}

// Supersede invalidates a receipt when a legacy host operation intervenes.
func (c *Control) Supersede() {
	c.Sequence++
	c.Last = nil
}
