package com.amin.v2v

import kotlinx.serialization.Serializable

/**
 * Mirrors macOS `VPNModels.swift` (`~/.config/overlay-vpn/store.json`) identically so configs
 * and Routing Groups can be imported/exported seamlessly between macOS, Linux, Windows, Android, and iOS.
 */
@Serializable
data class VPNUpstream(
    val kind: String = "system", // "system" | "vpn"
    val serverID: String? = null
)

@Serializable
data class VPNRule(
    val id: String,
    val target: String,
    val type: String = "domain", // "domain" | "pattern" | "ip_cidr" | "service"
    val label: String = "",
    val tag: String = "",
    val enabled: Boolean = true,
    val routeTarget: String = "auto",
    val targetServerID: String? = null
)

@Serializable
data class VPNRoutingGroup(
    val id: String,
    val name: String,
    val colorHex: String = "06b6d4",
    val isBuiltIn: Boolean = false,
    val isDirect: Boolean = false,
    val rules: List<VPNRule> = emptyList(),
    val activeOwnerServerID: String? = null
)

@Serializable
data class VPNServerConfig(
    val id: String,
    val groupID: String = "local",
    val proto: String = "VLESS",
    val remarks: String = "",
    val address: String = "",
    val port: Int = 443,
    val username: String = "",
    val secret: String = "",
    val method: String = "aes-256-gcm",
    val security: String = "none",
    val transport: String = "tcp",
    val sni: String = "",
    val wsHost: String = "",
    val path: String = "",
    val flow: String = "",
    val allowInsecure: Boolean = false
)

@Serializable
data class VPNStoreData(
    val servers: List<VPNServerConfig> = emptyList(),
    val routingGroups: List<VPNRoutingGroup> = emptyList(),
    val serverGroupIDs: Map<String, String> = emptyMap(),
    val defaultRouteGroupID: String? = null,
    val serverUpstreams: Map<String, VPNUpstream> = emptyMap(),
    val killSwitchEnabled: Boolean = false,
    val killSwitchRules: List<VPNRule> = emptyList()
)
