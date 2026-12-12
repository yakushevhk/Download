import Foundation

public enum ProxySupport {
    public static func apply(_ proxy: ProxySettings?, to configuration: URLSessionConfiguration) {
        guard let proxy, proxy.isEnabled, proxy.isValid else { return }
        var dictionary: [AnyHashable: Any] = [:]
        switch proxy.type {
        case .http:
            dictionary["HTTPEnable"] = true
            dictionary["HTTPProxy"] = proxy.host
            dictionary["HTTPPort"] = proxy.port
            dictionary["HTTPSEnable"] = true
            dictionary["HTTPSProxy"] = proxy.host
            dictionary["HTTPSPort"] = proxy.port
        case .socks5:
            dictionary["SOCKSEnable"] = true
            dictionary["SOCKSProxy"] = proxy.host
            dictionary["SOCKSPort"] = proxy.port
        }
        configuration.connectionProxyDictionary = dictionary
    }

    public static func commandLineURL(_ proxy: ProxySettings?) -> String? {
        proxy?.proxyURLString
    }
}
