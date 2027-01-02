// swift-tools-version: 6.3

import PackageDescription

let benchmarkDependencies: [Package.Dependency]
let benchmarkTargets: [Target]

#if os(Windows)
benchmarkDependencies = []
benchmarkTargets = []
#else
benchmarkDependencies = [
    .package(
        url: "https://github.com/ordo-one/package-benchmark",
        from: "1.32.0",
        traits: []
    )
]
benchmarkTargets = [
    .executableTarget(
        name: "MetaBrainCoreBenchmarks",
        dependencies: [
            "MetaBrainCore",
            .product(name: "Benchmark", package: "package-benchmark")
        ],
        path: "Benchmarks/MetaBrainCoreBenchmarks",
        plugins: [
            .plugin(name: "BenchmarkPlugin", package: "package-benchmark")
        ]
    ),
    .executableTarget(
        name: "MetaBrainCurrentBaseCapture",
        dependencies: [
            "MetaBrainCore",
            .product(name: "swift-leveldb-typed", package: "swift-leveldb")
        ],
        path: "Benchmarks/MetaBrainCurrentBaseCapture"
    )
]
#endif

let packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
    .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.2"),
    .package(
        url: "https://github.com/apple/swift-argument-parser.git",
        from: "1.5.0"
    ),
    .package(
        url: "https://github.com/x-sheep/swift-property-based.git",
        from: "1.2.0"
    ),
    .package(
        url: "https://github.com/OpenCow42/swift-leveldb.git",
        revision: "1.23"
    )
] + benchmarkDependencies

let package = Package(
    name: "metaBrain",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "MetaBrainCore",
            targets: ["MetaBrainCore"]
        ),
        .executable(
            name: "mb",
            targets: ["MetaBrainCLI"]
        ),
        .executable(
            name: "mbd",
            targets: ["MetaBrainServer"]
        )
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "MetaBrainCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "swift-leveldb-zstd", package: "swift-leveldb")
            ]
        ),
        .executableTarget(
            name: "MetaBrainCLI",
            dependencies: [
                "MetaBrainCore",
                "MetaBrainServerSupport",
                "MetaBrainReferenceDNS",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .target(
            name: "MetaBrainReferenceDNS",
            linkerSettings: [.linkedLibrary("ws2_32", .when(platforms: [.windows]))]
        ),
        .target(
            name: "MetaBrainServerSupport",
            dependencies: [
                "MetaBrainCore",
                .product(name: "Crypto", package: "swift-crypto")
            ],
            linkerSettings: [
                .linkedLibrary("ws2_32", .when(platforms: [.windows]))
            ]
        ),
        .executableTarget(
            name: "MetaBrainServer",
            dependencies: [
                "MetaBrainServerSupport",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .executableTarget(
            name: "MetaBrainCoreFuzzer",
            dependencies: [
                "MetaBrainCore"
            ],
            path: "Fuzzers/MetaBrainCoreFuzzer"
        ),
        .testTarget(
            name: "MetaBrainCoreTests",
            dependencies: [
                "MetaBrainCore"
            ]
        ),
        .testTarget(
            name: "MetaBrainCoreFuzzTests",
            dependencies: [
                "MetaBrainCore",
                .product(name: "PropertyBased", package: "swift-property-based")
            ]
        ),
        .testTarget(
            name: "MetaBrainServerSupportTests",
            dependencies: [
                "MetaBrainServerSupport"
            ]
        ),
    ] + benchmarkTargets,
    swiftLanguageModes: [.v6]
)
