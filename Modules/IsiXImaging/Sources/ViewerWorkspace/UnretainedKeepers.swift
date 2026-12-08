//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Who keeps an object without retaining it, so that the object can tell them
/// as it is released.
///
/// A window opened on another keeps that other in a field it does not retain,
/// which cannot be weak where code that was not recompiled reads it at its
/// offset. Nothing clears such a field: once the object it named is released
/// it names freed memory, and whatever reads it next crashes. The keeper is
/// noted here when it sets the field, with what makes it forget the object;
/// the object, as it is released, asks for those that keep it.
///
/// The object is known by its identity alone, which is never read as an
/// object, and the keepers are not retained either: one already released is
/// left out of the answer.
public struct UnretainedKeepers<Keeper: AnyObject, Forgetting> {
    private struct Entry {
        weak var keeper: Keeper?
        let forgetting: Forgetting
    }

    private var entries: [ObjectIdentifier: [Entry]] = [:]

    public init() {}

    /// `keeper` keeps the object of identity `kept` from now on, and
    /// `forgetting` is what makes it forget that object. A keeper with two
    /// fields on the same object notes each.
    public mutating func note(_ keeper: Keeper, keeps kept: ObjectIdentifier, forgetting: Forgetting) {
        entries[kept] = (entries[kept] ?? []).filter { $0.keeper != nil } + [Entry(keeper: keeper, forgetting: forgetting)]
    }

    /// The object of identity `released` is being released: those that keep
    /// it and are still alive, each with what makes it forget, in the order
    /// they were noted. Nothing is known of the identity afterwards, which
    /// another object may take.
    public mutating func keepers(ofReleased released: ObjectIdentifier) -> [(keeper: Keeper, forgetting: Forgetting)] {
        (entries.removeValue(forKey: released) ?? []).compactMap { entry in
            entry.keeper.map { ($0, entry.forgetting) }
        }
    }

    /// How many objects have a keeper noted, alive or not.
    public var keptCount: Int { entries.count }
}
