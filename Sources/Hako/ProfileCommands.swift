import Foundation

/// Colima の VM に割り当てる CPU 数・メモリ・ディスク(GB 単位の整数)
struct ProfileResources: Equatable {
    var cpus: Int
    var memoryGiB: Int
    var diskGiB: Int

    /// `colima start` の既定値
    static let colimaDefault = ProfileResources(cpus: 2, memoryGiB: 2, diskGiB: 100)
}
