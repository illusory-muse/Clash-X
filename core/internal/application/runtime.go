// Package application coordinates changes without depending on an engine or transport.
package application

import (
	"errors"
	"fmt"
)

var (
	ErrPublish = errors.New("无法保存配置")
	ErrRestore = errors.New("无法确认当前运行配置，请重启服务")
)

// RuntimeChange runs under the host's exclusive runtime lock. Apply may fail
// after partial changes, so it must also support the reverse transition.
type RuntimeChange[T any] struct {
	Apply      func(from, to T) error
	Verify     func(T) error
	Accept     func(T)
	Invalidate func()
}

// Commit publishes only verified state. A failed restore takes precedence over
// the original error so callers cannot mistake it for a normal rejection.
func (c RuntimeChange[T]) Commit(before, next T, publish func() error) (result error) {
	// A panic may happen after publication or with an engine lock still held.
	// A blind reverse transition could diverge from disk or block forever.
	defer func() {
		if recover() != nil {
			c.Invalidate()
			result = ErrRestore
		}
	}()
	transition := func(from, to T) error {
		if err := c.Apply(from, to); err != nil {
			return err
		}
		return c.Verify(to)
	}
	cause := transition(before, next)
	if cause == nil && publish != nil {
		if err := publish(); err != nil {
			cause = fmt.Errorf("%w: %v", ErrPublish, err)
		}
	}
	if cause == nil {
		c.Accept(next)
		return nil
	}
	if err := transition(next, before); err != nil {
		c.Invalidate()
		return fmt.Errorf("%w: %v", ErrRestore, err)
	}
	c.Accept(before)
	return cause
}
