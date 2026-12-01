import Foundation

enum LanSubnet {
    /// 保留网卡的真实前缀；发现包的扫描范围上限不应限制直连地址匹配。
    static func cidr(address: UInt32, mask: UInt32) -> String? {
        let suffix = ~mask
        guard mask != 0, suffix & (suffix &+ 1) == 0 else { return nil }
        return "\(Subnet.dotted(address))/\(mask.nonzeroBitCount)"
    }

    /// Subnet.targets 的首项是广播地址，权限探测必须使用其他主机的单播地址。
    static func permissionProbe(from targets: [UInt32]) -> String? {
        targets.dropFirst().first.map(Subnet.dotted)
    }
}
