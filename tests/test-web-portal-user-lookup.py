#!/usr/bin/env python3
"""One name, one account, in sign-in and in administration alike.

Both paths looked a user up with `name LIKE[cd] %@`. LIKE reads `*` and `?` as
wildcards, so a name carrying one matched accounts it does not equal; and when
several matched, the administration page kept the first while sign-in kept the
last, so an administrator could be editing a different account from the one
being signed in to.

A forgotten password resolves by the same rule, by name, by email or by both:
it used to reset every account whose name, or email, began and ended with what
was typed.
"""
from pathlib import Path
import subprocess, sys, tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import is_swift, source_text  # noqa: E402

# The shared lookup is HorosWebPortalUserLookup to Objective-C and
# WebPortalUserLookup to Swift.
for name in ('WebPortalDatabase', 'WebPortalConnection', 'WebPortalUser'):
    source = source_text(name)
    assert 'name LIKE[cd]' not in source, f'{name} still matches user names as a pattern'
    lookup = 'WebPortalUserLookup.' if is_swift(name) else 'HorosWebPortalUserLookup'
    assert lookup in source, f'{name} no longer uses the shared lookup'
connection = source_text('WebPortalConnection')
for user, plugin in (('u', 'true'), ('self.user', 'false')):
    gate = f'if requiresSecondFactor {{ beginFactor(for: {user}, plugin: {plugin}); return }}'
    assert gate in connection, 'every first-factor provider must stop before publishing the user'
assert 'account.objectID.uriRepresentation().absoluteString' in connection, 'the enrollment must follow the account, not its spelling'
if is_swift('WebPortalConnection'):
    assert 'WebPortalUserLookup.user(among: matches ?? [], forName: username)' in connection, \
        'sign-in no longer resolves by the shared rule'
    fetch = '.fetch(r)'
else:
    assert 'userAmong: matches forName: username' in connection, 'sign-in no longer resolves by the shared rule'
    fetch = 'executeFetchRequest: r error: nil'
assert fetch in connection, 'sign-in no longer fetches the matching users'
assert 'lastObject' not in connection.split(fetch)[1][:200], \
    'sign-in still takes whichever match came last'
# A name typed in another case finds the account and can never match its password,
# because the digest is taken over the name as typed. Say so where it can be read.
assert 'the name is registered as' in connection, \
    'a sign-in refused for the spelling of the name is still logged as a wrong password'
assert 'Unsuccessful login attempt with invalid password' in connection, \
    'the generic refusal message is gone'

source = r'''
import CoreData
import Foundation

// A throwaway in-memory store, so the rule is exercised on real managed objects.
let model = NSManagedObjectModel()
let entity = NSEntityDescription()
entity.name = "User"
entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
let attribute = NSAttributeDescription()
attribute.name = "name"
attribute.attributeType = .stringAttributeType
let emailAttribute = NSAttributeDescription()
emailAttribute.name = "email"
emailAttribute.attributeType = .stringAttributeType
emailAttribute.isOptional = true
entity.properties = [attribute, emailAttribute]
model.entities = [entity]
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator

@discardableResult
func make(_ name: String, email: String? = nil) -> NSManagedObject {
    let user = NSEntityDescription.insertNewObject(forEntityName: "User", into: context)
    user.setValue(name, forKey: "name")
    user.setValue(email, forKey: "email")
    return user
}
func matches(_ name: String) -> [NSManagedObject] {
    let request = NSFetchRequest<NSManagedObject>(entityName: "User")
    request.predicate = WebPortalUserLookup.predicate(forName: name)
    return try! context.fetch(request)
}
func lookup(_ name: String) -> String? {
    WebPortalUserLookup.user(among: matches(name), forName: name)?.value(forKey: "name") as? String
}

make("Alice"); make("bob"); make("Zoé")
// The ordinary cases still work, case and diacritics included.
precondition(lookup("Alice") == "Alice")
precondition(lookup("alice") == "Alice", "sign-in stays insensitive to case")
precondition(lookup("ALICE") == "Alice")
precondition(lookup("BOB") == "bob")
precondition(lookup("zoe") == "Zoé", "diacritics stay insensitive")
precondition(lookup("carol") == nil)
// The wildcards LIKE used to honour are now ordinary characters.
for pattern in ["*", "A*", "?????", "Alic?", "*b*"] {
    precondition(lookup(pattern) == nil, "\(pattern) must not match anyone")
}
make("*")
precondition(lookup("*") == "*", "a name that is literally an asterisk matches itself only")
precondition(lookup("Alice") == "Alice")
// Two accounts differing only in case resolve the same way everywhere: exactly,
// or not at all.
make("ALICE")
precondition(lookup("Alice") == "Alice", "an exact match wins over an ambiguous one")
precondition(lookup("ALICE") == "ALICE")
precondition(lookup("alice") == nil, "an ambiguous name must not pick one of them")

func reset(_ name: String, _ email: String = "") -> String? {
    WebPortalUserLookup.account(forName: name, email: email) { predicate in
        let request = NSFetchRequest<NSManagedObject>(entityName: "User")
        request.predicate = predicate
        return try! context.fetch(request)
    }?.value(forKey: "name") as? String
}
make("anna", email: "anna@example.test"); make("Ada", email: "shared@example.test"); make("Eva", email: "shared@example.test")
make("Renée", email: "renee@example.test"); make("nomail")
// Part of a name, or of an email, names no one.
for part in ["a", "an", "A", "ann", "e", "*", "a*", "???"] { precondition(reset(part) != "anna" && reset(part) != "Ada", "\(part) must not reset anyone it only resembles") }
for part in ["a", "@", "test", "example.test", "nna@example.test", "*", "*@example.test"] { precondition(reset("", part) == nil, "\(part) is no one's email") }
precondition(reset("anna") == "anna" && reset("ANNA") == "anna" && reset("renee") == "Renée")
precondition(reset("", "Anna@Example.test") == "anna", "an email is read without its case")
precondition(reset("", "shared@example.test") == nil, "an email two accounts share names neither")
precondition(reset("Ada", "shared@example.test") == "Ada", "the name tells them apart")
precondition(reset("Ada", "anna@example.test") == nil, "the two must be of the same account")
precondition(reset("nomail", "anna@example.test") == nil && reset("nomail") == "nomail")
precondition(reset("alice") == nil, "an ambiguous name resets no one")
precondition(reset("", "") == nil)
for quoted in ["' OR name LIKE '*", "\" OR 1==1", "anna' AND '1'=='1", "%@"] {
    precondition(reset(quoted) == nil && reset("", quoted) == nil, "typed text is a value, not a condition")
}
print("PASS: equality not pattern, case and diacritics still insensitive, ambiguity refused rather than resolved by order")
'''
with tempfile.TemporaryDirectory(prefix='horos-portal-lookup-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source)
    subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/WebPortalUserLookup.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
