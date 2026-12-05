# rbx-algorithms
Collection of algorithms and data structures for Luau, strictly typed (new solver) and optimized for native Luau on both x64 and ARM64.

## Installation

### Wally

```toml
[dependencies]
algorithms = "daily3014/algorithms@0.1.0"
```

### Pesde

```sh
pesde add daily3014/algorithms
```

## Usage

All groups and algorithms are lazy-loaded on first index via static `require()` loaders, so requiring the root loads only the proxy table (~1.7 ms, ~72 KB).

```luau
local Algorithms = require(path.to.Algorithms)

-- Optional: eagerly load specific modules or entire groups
Algorithms.Preload({ "Checksums/*", "Encoding/JSON", "DataStructures/RingBuffer" })

-- Use any algorithm directly (bind hot modules to a local)
local CRC32 = Algorithms.Checksums.CRC32
local JSON = Algorithms.Encoding.JSON
local RingBuffer = Algorithms.DataStructures.RingBuffer

local Hash = CRC32("Hello World")
local Decoded = JSON.Decode('{"ok":true}')

local Queue = RingBuffer.New(64)
Queue:Push("Packet")

-- Optional: release cached lookup tables and scratch buffers in already-loaded modules
Algorithms.ClearCaches()
```

## Algorithms

- **Checksums:** `Adler32`, `CRC32`
- **DataStructures:** `RingBuffer`, `SinglyLinkedList`, `DoublyLinkedList`, `BinaryHeap`, `BitSet`, `LRUCache`, `DisjointSet`, `SlotMap`, `Trie`, `BloomFilter`
- **Encoding:** `Base64`, `Hexadecimal`, `JSON` *(RFC 8259)*, `MessagePack` *(WIP)*
- **Pathfinding:** `AStar` *(3D vector + flat-buffer 2D grid)*, `Dijkstra`, `BFS`, `FlowField`, `JumpPointSearch`, `TopologicalSort`
- **Search:** `BinarySearch`, `FuzzySearch` *(Levenshtein, Damerau-Levenshtein, Jaro-Winkler, Rank)*, `StringSearch` *(BMH, KMP, FindAll)*
- **Sorting:** `RadixSort` *(u32, i32, f32, index-permutation f32)*
- **Spatial:** `SpatialHashGrid`, `Quadtree`, `Octree`, `BVH` *(AABB, sphere, raycast)*

## Benchmarks

Measured with `luau.exe --codegen -O2` (Luau 0.748, x64, pure Luau). All modules compile with 0 register-allocation errors on both `x64_ms` and `a64`.

### Checksums

#### Adler32
| Provider            | Speed     | Relative Speedup |
|---------------------|-----------|------------------|
| 0x5eal/luau-unzip   | 113 MB/s  | -                |
| sircfenner/png-luau | 409 MB/s  | 3.62x faster     |
| **rbx-algorithms**  | 5.00 GB/s | 44.2x faster     |

#### CRC32
| Provider            | Speed     | Relative Speedup |
|---------------------|-----------|------------------|
| sircfenner/png-luau | 76.9 MB/s | -                |
| 0x5eal/luau-unzip   | 91.9 MB/s | 1.20x faster     |
| **rbx-algorithms**  | 1.66 GB/s | 21.6x faster     |

### Encoding

#### Base64 (64 KB)
| Operation | Speed     |
|-----------|-----------|
| Encode    | 1.91 GB/s |
| Decode    | 3.81 GB/s |

#### Hexadecimal (64 KB)
| Operation | Speed     |
|-----------|-----------|
| ToHex     | 983 MB/s  |
| FromHex   | 1.87 GB/s |

#### JSON (pure Luau, no `integer` library)
| Workload                      | Encode    | Decode    |
|-------------------------------|-----------|-----------|
| String-heavy (37 KB)          | 1.25 GB/s | 1.12 GB/s |
| Mixed API objects (48 KB)     | 175 MB/s  | 116 MB/s  |
| Numeric array (13 KB, mixed)  | 120 MB/s  | 117 MB/s  |

### DataStructures, Spatial, Pathfinding & Sorting

| Benchmark | Result |
|-----------|--------|
| `RingBuffer` (10k push+pop @ 1k queued) | 495 µs (**8.0x faster** than `table.remove`) |
| `BitSet:PopCount` (65,536 bits) | 5.19 µs |
| `SpatialHashGrid:QueryRadius` (2,000 entities) | 1.58 µs / query |
| `JumpPointSearch` (64x64 obstacle grid) | 96.9 µs (**8.5x faster** than `AStar.GridSearch`) |
| `RadixSort.SortF32` (20,000 floats) | 441 µs (**2.6x faster** than `table.sort`) |

### Lazy Loading

| Operation | Time | Memory |
|-----------|------|--------|
| `require(Algorithms)` (root only) | 1.72 ms | 72 KB |
| `Preload` all 7 groups | 38.7 ms | 443 KB |
