// Package logbuf хранит последние записи журнала в памяти и раздаёт их
// подписчикам (поток WatchLogs). Все записи дублируются в stderr → journald.
package logbuf

import (
	"fmt"
	"io"
	"os"
	"sync"
	"time"

	"github.com/sagernet/sing-box/log"
)

type Level int

const (
	Debug Level = iota + 1
	Info
	Warn
	Error
)

func (l Level) String() string {
	switch l {
	case Debug:
		return "DEBUG"
	case Info:
		return "INFO"
	case Warn:
		return "WARN"
	default:
		return "ERROR"
	}
}

type Entry struct {
	Time    time.Time
	Level   Level
	Message string
	Reset   bool
}

type Buffer struct {
	mu      sync.Mutex
	entries []Entry
	next    int
	full    bool
	subs    map[chan Entry]struct{}
	out     io.Writer
}

func New(capacity int) *Buffer {
	return &Buffer{
		entries: make([]Entry, capacity),
		subs:    make(map[chan Entry]struct{}),
		out:     os.Stderr,
	}
}

// SetOutput меняет поток, куда дублируются записи (по умолчанию stderr).
func (b *Buffer) SetOutput(w io.Writer) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.out = w
}

func (b *Buffer) Add(level Level, format string, args ...any) {
	b.add(Entry{Time: time.Now(), Level: level, Message: fmt.Sprintf(format, args...)}, true)
}

func (b *Buffer) Debugf(format string, args ...any) { b.Add(Debug, format, args...) }
func (b *Buffer) Infof(format string, args ...any)  { b.Add(Info, format, args...) }
func (b *Buffer) Warnf(format string, args ...any)  { b.Add(Warn, format, args...) }
func (b *Buffer) Errorf(format string, args ...any) { b.Add(Error, format, args...) }

func (b *Buffer) add(e Entry, echo bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if echo {
		fmt.Fprintf(b.out, "%s %s\n", e.Level, e.Message)
	}
	b.entries[b.next] = e
	b.next = (b.next + 1) % len(b.entries)
	if b.next == 0 {
		b.full = true
	}
	for ch := range b.subs {
		select {
		case ch <- e:
		default: // медленный подписчик теряет записи, но не тормозит демон
		}
	}
}

// Clear drops the journal history and orders a reset before all new entries.
func (b *Buffer) Clear() {
	b.mu.Lock()
	defer b.mu.Unlock()
	clear(b.entries)
	b.next = 0
	b.full = false
	for ch := range b.subs {
		// Dropping the backlog guarantees room for the reset even if a
		// subscriber is slow. The subscriber may still be reading.
		for range len(ch) {
			select {
			case <-ch:
			default:
			}
		}
		ch <- Entry{Reset: true}
	}
}

// Subscribe возвращает снимок буфера и канал новых записей.
func (b *Buffer) Subscribe() ([]Entry, <-chan Entry, func()) {
	b.mu.Lock()
	defer b.mu.Unlock()
	var snapshot []Entry
	if b.full {
		snapshot = append(snapshot, b.entries[b.next:]...)
	}
	snapshot = append(snapshot, b.entries[:b.next]...)
	ch := make(chan Entry, 256)
	b.subs[ch] = struct{}{}
	return snapshot, ch, func() {
		b.mu.Lock()
		defer b.mu.Unlock()
		if _, ok := b.subs[ch]; ok {
			delete(b.subs, ch)
			close(ch)
		}
	}
}

// SingBoxWriter принимает журнал sing-box (log.PlatformWriter).
// sing-box сам пишет в stderr, поэтому здесь записи только попадают в буфер.
type SingBoxWriter struct{ *Buffer }

func (w SingBoxWriter) WriteMessage(level log.Level, message string) {
	var l Level
	switch {
	case level <= log.LevelError:
		l = Error
	case level == log.LevelWarn:
		l = Warn
	case level == log.LevelInfo:
		l = Info
	default:
		l = Debug
	}
	w.add(Entry{Time: time.Now(), Level: l, Message: "sing-box: " + message}, false)
}
