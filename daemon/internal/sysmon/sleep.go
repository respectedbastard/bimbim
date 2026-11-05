// Package sysmon следит за системными событиями, влияющими на туннель.
package sysmon

import (
	"context"
	"fmt"

	"github.com/godbus/dbus/v5"
)

// WatchResume вызывает onResume при каждом выходе системы из сна
// (сигнал PrepareForSleep(false) от systemd-logind). Блокируется до отмены ctx.
func WatchResume(ctx context.Context, onResume func()) error {
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		return fmt.Errorf("connect system bus: %w", err)
	}
	defer conn.Close()

	err = conn.AddMatchSignal(
		dbus.WithMatchObjectPath("/org/freedesktop/login1"),
		dbus.WithMatchInterface("org.freedesktop.login1.Manager"),
		dbus.WithMatchMember("PrepareForSleep"),
	)
	if err != nil {
		return fmt.Errorf("subscribe to PrepareForSleep: %w", err)
	}
	signals := make(chan *dbus.Signal, 8)
	conn.Signal(signals)
	for {
		select {
		case <-ctx.Done():
			return nil
		case sig, ok := <-signals:
			if !ok {
				return fmt.Errorf("system bus connection closed")
			}
			if sig.Name != "org.freedesktop.login1.Manager.PrepareForSleep" || len(sig.Body) != 1 {
				continue
			}
			if goingToSleep, ok := sig.Body[0].(bool); ok && !goingToSleep {
				onResume()
			}
		}
	}
}
