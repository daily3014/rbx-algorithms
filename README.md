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
- **Compression:** `LZ4` *(framed & raw block compression)*
- **DataStructures:** `RingBuffer`, `SinglyLinkedList`, `DoublyLinkedList`, `BinaryHeap`, `BitSet`, `LRUCache`, `DisjointSet`, `SlotMap`, `Trie`, `BloomFilter`
- **Encoding:** `Base64`, `Hexadecimal`, `JSON` *(RFC 8259)*, `MessagePack` *(schema-less, native `buffer` & `vector`)*
- **Pathfinding:** `AStar` *(3D vector + flat-buffer 2D grid)*, `Dijkstra`, `BFS`, `FlowField`, `JumpPointSearch`, `TopologicalSort`
- **Search:** `BinarySearch`, `FuzzySearch` *(Myers/Hyyro bit-parallel Levenshtein & Damerau-Levenshtein, Jaro-Winkler, Rank)*, `StringSearch` *(Sunday QuickSearch, BMH, KMP, FindAll)*
- **Sorting:** `RadixSort` *(u32, i32, f32, index-permutation f32)*
- **Spatial:** `SpatialHashGrid`, `Quadtree`, `Octree`, `BVH` *(midpoint & binned SAH, AABB, sphere, front-to-back raycast)*

## Benchmarks

Measured with `luau.exe --codegen -O2` (Luau 0.749, x64, pure Luau). All modules compile with 0 register-allocation errors on both `x64_ms` and `a64`.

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

### Compression

#### LZ4
| Workload                       | Ratio  | Compress  | Decompress |
|--------------------------------|--------|-----------|------------|
| Structured JSON API (34 KB)    | 6.47x  | 439 MB/s  | 548 MB/s   |
| Voxel / repetitive (64 KB)     | 236x   | 1.10 GB/s | 1.97 GB/s  |
| Incompressible random (64 KB)  | 1.00x  | 2.41 GB/s | 12.9 GB/s  |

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

#### MessagePack (schema-less)
| Workload                                | Wire Size vs JSON | Encode   | Decode   | Speedup vs JSON       |
|-----------------------------------------|-------------------|----------|----------|-----------------------|
| 200-user API objects (18 KB)            | 65.8% *(25.3% w/ LZ4)* | 147 MB/s | 114 MB/s | **1.54x** enc / **1.80x** dec |
| 2,000-number array (mixed int/`f32`)    | 62.4%             | 31.6 µs  | 26.1 µs  | **3.23x** enc / **4.16x** dec |
| 256-key dictionary                      | —                 | —        | 13.6 µs  | **2.33x** dec         |
| 500-entity snapshot (`vector`+`buffer`) | 37 KB *(14.7 KB w/ LZ4)* | 211 MB/s | 171 MB/s | Native `vector`/`buffer` |

### DataStructures, Spatial, Pathfinding & Sorting

| Benchmark | Result |
|-----------|--------|
| `RingBuffer` (10k push+pop @ 1k queued) | 495 µs (**8.0x faster** than `table.remove`) |
| `BitSet:PopCount` (65,536 bits) | 5.19 µs |
| `SpatialHashGrid:QueryRadius` (2,000 entities) | 1.58 µs / query |
| `JumpPointSearch` (64x64 obstacle grid) | 96.9 µs (**8.5x faster** than `AStar.GridSearch`) |
| `RadixSort.SortF32` (20,000 floats) | 441 µs (**2.6x faster** than `table.sort`) |
| `FuzzySearch` (Myers / Hyyro bit-parallel, 200x 20-char) | 88–90 µs (**11.8x–13.5x faster** than DP) |
| `StringSearch.FindSunday` (67 KB text) | 39.5 µs (**1.75x faster** than BMH) |
| `BVH.BuildSAH` + `Raycast` (1,500 clustered, 500 rays) | 433 µs (**1.36x faster** than midpoint BVH) |

### Lazy Loading

| Operation | Time | Memory |
|-----------|------|--------|
| `require(Algorithms)` (root only) | 1.72 ms | 72 KB |
| `Preload` all 8 groups | ~40 ms | ~480 KB |
