package auth

import (
	"context"
	"fmt"

	"github.com/godbus/dbus/v5"
)

// Polkit проверяет права через org.freedesktop.PolicyKit1 на системной шине.
type Polkit struct {
	conn   *dbus.Conn
	action string
}

func NewPolkit(action string) (*Polkit, error) {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return nil, fmt.Errorf("connect system bus: %w", err)
	}
	return &Polkit{conn: conn, action: action}, nil
}

type polkitSubject struct {
	Kind    string
	Details map[string]dbus.Variant
}

type polkitResult struct {
	IsAuthorized bool
	IsChallenge  bool
	Details      map[string]string
}

func (p *Polkit) Check(ctx context.Context, peer Peer) error {
	startTime, err := processStartTime(peer.PID)
	if err != nil {
		return fmt.Errorf("read start time of pid %d: %w", peer.PID, err)
	}
	subject := polkitSubject{
		Kind: "unix-process",
		Details: map[string]dbus.Variant{
			"pid":        dbus.MakeVariant(uint32(peer.PID)),
			"start-time": dbus.MakeVariant(startTime),
			"uid":        dbus.MakeVariant(int32(peer.UID)),
		},
	}
	var result polkitResult
	// flags=0: без интерактивного запроса пароля — либо разрешено, либо нет.
	err = p.conn.Object("org.freedesktop.PolicyKit1", "/org/freedesktop/PolicyKit1/Authority").
		CallWithContext(ctx, "org.freedesktop.PolicyKit1.Authority.CheckAuthorization", 0,
			subject, p.action, map[string]string{}, uint32(0), "").
		Store(&result)
	if err != nil {
		return fmt.Errorf("polkit: %w", err)
	}
	if !result.IsAuthorized {
		return ErrDenied
	}
	return nil
}

func (p *Polkit) Close() error { return p.conn.Close() }
