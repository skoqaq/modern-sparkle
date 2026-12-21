package main

import (
	"fmt"
	"testing"
	"time"
)

func BenchmarkConnectionFilter10000(b *testing.B) {
	a := App{connections: connectionSnapshot{search: map[string]string{}}}
	for i := 0; i < 10000; i++ {
		id := fmt.Sprint(i)
		host := fmt.Sprintf("region-%02d.example.test", i%20)
		a.connections.rows = append(a.connections.rows, map[string]any{"id": id, "metadata": map[string]any{"host": host}})
		a.connections.search[id] = host
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		a.connections.when = time.Now()
		page, e := a.connectionsView(Args{Text: "region-02", Key: "Host", Limit: 100})
		if e != nil || page["count"] != 500 {
			b.Fatal(page["count"], e)
		}
	}
}
