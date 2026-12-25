//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Synchronization

/// Preferences that hold for the running launch alone, merged into the
/// argument domain, which lives as long as the process: they hide what is
/// stored without changing it. Replacing that domain would drop the arguments
/// the launch was given.
public final class LaunchOnlyValues: Sendable {
    private let defaults: UserDefaults
    /// The names of what `lend` added and the launch had not been given. The
    /// lock also covers each merge, which reads the domain and sets it back whole.
    private let lent = Mutex<Set<String>>([])

    public init(in defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// `values`, by name, for as long as the process lives.
    public func give(_ values: [String: Any]) {
        guard !values.isEmpty else { return }
        lent.withLock { _ in merge(values) }
    }

    /// `values`, by name, until `takeBack`. What replaces an argument of the
    /// launch stays, as `give`: the launch keeps saying what it opens.
    public func lend(_ values: [String: Any]) {
        guard !values.isEmpty else { return }
        lent.withLock { lent in
            let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            lent.formUnion(values.keys.filter { arguments[$0] == nil })
            merge(values)
        }
    }

    /// Those of `names` that were lent show again what is stored.
    public func takeBack(_ names: [String]) {
        lent.withLock { lent in
            let returned = lent.intersection(names)
            guard !returned.isEmpty else { return }
            lent.subtract(returned)
            let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(arguments.filter { !returned.contains($0.key) }, forName: UserDefaults.argumentDomain)
        }
    }

    private func merge(_ values: [String: Any]) {
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments.merge(values) { _, given in given }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}
