// Zero-copy Concrete SHM consumer (Go reference implementation).
//
// Opens /dev/shm/concrete.data with O_RDONLY, memory-maps the 4 KB slab
// (PROT_READ, MAP_SHARED) via the raw syscall layer, and prints every
// 64-byte block whose payload changes. No locks, no writes, no network.
//
// Usage:
//   go run reader.go                 # watch all 64 blocks
//   go run reader.go -once           # print current blocks and exit
package main

import (
	"flag"
	"fmt"
	"log"
	"syscall"
	"time"
)

const (
	slabPath   = "/dev/shm/concrete.data"
	slabSize   = 4096
	blockSize  = 64
	blockCount = slabSize / blockSize
)

func blockText(slab []byte, i int) []byte {
	b := slab[i*blockSize : (i+1)*blockSize]
	end := len(b)
	for end > 0 && b[end-1] == 0 {
		end--
	}
	return b[:end]
}

func main() {
	once := flag.Bool("once", false, "print current blocks and exit")
	intervalMs := flag.Int("interval-ms", 20, "poll interval in milliseconds")
	flag.Parse()

	fd, err := syscall.Open(slabPath, syscall.O_RDONLY|syscall.O_CLOEXEC, 0)
	if err != nil {
		log.Fatalf("open(%s): %v (is the Concrete engine running?)", slabPath, err)
	}
	defer syscall.Close(fd)

	// Wait until the engine has created the 4 KB slab.
	for {
		var st syscall.Stat_t
		if err := syscall.Fstat(fd, &st); err != nil {
			log.Fatalf("fstat: %v", err)
		}
		if st.Size >= slabSize || st.Size > 0 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}

	slab, err := syscall.Mmap(fd, 0, slabSize, syscall.PROT_READ, syscall.MAP_SHARED)
	if err != nil {
		log.Fatalf("mmap: %v", err)
	}
	defer syscall.Munmap(slab)

	fmt.Printf("reader: mapped %s (%d bytes, PROT_READ)\n", slabPath, slabSize)

	snapshot := make([][]byte, blockCount)
	for i := 0; i < blockCount; i++ {
		snapshot[i] = blockText(slab, i)
		if len(snapshot[i]) > 0 {
			fmt.Printf("BLOCK %d = %s\n", i, snapshot[i])
		}
	}
	if *once {
		return
	}

	for {
		time.Sleep(time.Duration(*intervalMs) * time.Millisecond)
		for i := 0; i < blockCount; i++ {
			payload := blockText(slab, i)
			if string(payload) != string(snapshot[i]) {
				snapshot[i] = payload
				fmt.Printf("BLOCK %d = %s\n", i, payload)
			}
		}
	}
}
