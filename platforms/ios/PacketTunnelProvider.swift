import Foundation
import NetworkExtension

/// Native iOS NetworkExtension PacketTunnelProvider template for `v2v`.
/// Reuses the exact `VPNURIParser.buildGroupSingBoxConfig(...)` JSON produced from
/// the shared `VPNStoreData` models on macOS, passed via `providerConfiguration`.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        settings.dnsSettings = NEDNSSettings(servers: ["1.1.1.1"])
        settings.mtu = 1400

        setTunnelNetworkSettings(settings) { error in
            if let error {
                completionHandler(error)
                return
            }
            // Start `LibboxNewService(configJSON, ...)` with the sing-box JSON from `protocolConfiguration.providerConfiguration["singBoxJSON"]`.
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        // Stop `Libbox` service cleanly here.
        completionHandler()
    }
}
