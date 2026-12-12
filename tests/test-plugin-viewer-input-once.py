#!/usr/bin/env python3
"""A mouse or key event of a 2D viewer reaches the plugins of version 1 once.

The image view asks the plugin host about an event more than once when no
plugin took it: a drag at the top of its handler and again where the plugins of
the former SDK are asked, the press again as the drag it starts with, and when
a click is replayed as a drag. A plugin that counts events or adds up movements
would count each of those twice or more.

Source-level contract:

- the host keeps, by kind, the last event it gave the plugins in a view and
  what they answered, and answers the same event in the same view from that
  without calling a handler again;
- it records the answer after every handler was asked, whatever they said;
- the plugins of the former SDK are still asked by the view, on their own way.
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def code(path):
    """A source without its comments."""
    return '\n'.join(line.split('//')[0] for line in (root / path).read_text(encoding='utf-8').split('\n'))


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


interaction = code('Horos/Sources/IsiXPluginHost+ViewerInteraction.swift')
takes = block(interaction, 'func takesViewerInput(_ event: NSEvent, in view: DCMView) -> Bool')
answered = takes.find('if let answer = answeredInputs[kind], answer.event === event, answer.view === view { return answer.taken }')
asked = takes.find('runtime.handleInput(input)')
recorded = takes.find('answeredInputs[kind] = AnsweredViewerInput(event: event, view: view, taken: taken)')
if not takes:
    failures.append('the plugin host no longer has takesViewerInput(_:in:)')
elif answered < 0 or asked < 0 or not answered < asked:
    failures.append('the host does not answer an event it already gave the plugins before asking the handlers again')
elif recorded < asked or takes.find('return taken', recorded) < 0 or takes.count('runtime.handleInput(input)') != 1:
    failures.append('the host does not record what the handlers answered once every one of them was asked')

record = block(interaction, 'struct AnsweredViewerInput')
if 'let event: NSEvent' not in record or 'weak var view: DCMView?' not in record:
    failures.append('the answered event is not kept by identity, with the view it was given in held weakly')
if 'var answeredInputs: [IsiXViewerInput.Kind: AnsweredViewerInput] = [:]' not in code('Horos/Sources/IsiXPluginHost.swift'):
    failures.append('the host does not keep one answered event of each kind')

# The view still asks the plugins of the former SDK itself, each time it did.
tools = code('Horos/Sources/DCMView+Tools.swift')
former = block(tools, 'func event(toPlugins event: NSEvent!) -> Bool')
if 'IsiXPluginHost.shared.takesViewerInput(event, in: self)' not in former or 'handleEvent(event, forViewer:' not in former:
    failures.append('the view no longer asks the plugins of version 1 and then those of the former SDK about an event')

if failures:
    for failure in failures:
        print('FAIL:', failure, file=sys.stderr)
    sys.exit(1)
print('PASS: an event of a 2D viewer is given once to the plugins of version 1, and its answer stands when the view asks again')
