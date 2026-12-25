#!/usr/bin/env python3
"""Writes phone-buttons/Clash Play.shortcut and Clash Deck.shortcut: each asks Clash Hands on this Mac
(http://<mac>.local:8765/<token>/play|deck) and shows its answer as a notification. Signed with `shortcuts sign`
so an iPhone can import them; then add them to Control Center (Add a Control > Shortcut)."""
import os, plistlib, subprocess, uuid, socket
home = os.environ.get('CR_EYE_HOME', os.path.expanduser('~/Desktop/cr-eye'))
token = open(os.path.join(home, '.token')).read().strip()
def tailscale_name():
    """The Mac's Tailscale name (MagicDNS), so the buttons work away from home too. None until Tailscale is set up."""
    import json
    for ts in ['/Applications/Tailscale.app/Contents/MacOS/Tailscale', '/usr/local/bin/tailscale', '/opt/homebrew/bin/tailscale']:
        if os.path.exists(ts):
            r = subprocess.run([ts, 'status', '--json'], capture_output=True, text=True)
            try: return json.loads(r.stdout)['Self']['DNSName'].rstrip('.') or None
            except Exception: return None
    return None
ts = tailscale_name()
host = ts or subprocess.run(['scutil', '--get', 'LocalHostName'], capture_output=True, text=True).stdout.strip() + '.local'
print('Mac address:', host, '(Tailscale: works anywhere)' if ts else '(home Wi-Fi only: set up Tailscale, then run this again)')
out = os.path.join(home, 'phone-buttons'); os.makedirs(out, exist_ok=True)
for name, path, glyph, color in [('Clash Play', 'play', 59446, 4282601983), ('Clash Deck', 'deck', 59511, 4251333119)]:
    u = str(uuid.uuid4()).upper()
    wf = {
        'WFWorkflowMinimumClientVersion': 900, 'WFWorkflowClientVersion': '2302.0.4',
        'WFWorkflowIcon': {'WFWorkflowIconStartColor': color, 'WFWorkflowIconGlyphNumber': glyph},
        'WFWorkflowTypes': [], 'WFWorkflowInputContentItemClasses': [], 'WFWorkflowImportQuestions': [],
        'WFWorkflowActions': [
            {'WFWorkflowActionIdentifier': 'is.workflow.actions.downloadurl',
             'WFWorkflowActionParameters': {'UUID': u, 'WFURL': f'http://{host}:8765/{token}/{path}', 'WFHTTPMethod': 'GET'}},
            {'WFWorkflowActionIdentifier': 'is.workflow.actions.notification',
             'WFWorkflowActionParameters': {'WFNotificationActionTitle': name, 'WFNotificationActionBody': {
                 'WFSerializationType': 'WFTextTokenString',
                 'Value': {'string': '￼', 'attachmentsByRange': {'{0, 1}': {'Type': 'ActionOutput', 'OutputName': 'Contents of URL', 'OutputUUID': u}}}}}},
        ],
    }
    raw = os.path.join(out, f'.{name}.unsigned.shortcut')
    with open(raw, 'wb') as f: plistlib.dump(wf, f, fmt=plistlib.FMT_BINARY)
    dst = os.path.join(out, f'{name}.shortcut')
    r = subprocess.run(['shortcuts', 'sign', '--mode', 'anyone', '--input', raw, '--output', dst], capture_output=True, text=True)
    os.remove(raw)
    print(name, '->', dst if r.returncode == 0 else 'sign failed: ' + (r.stderr or r.stdout).strip()[:200])
print('URL base:', f'http://{host}:8765/<token>/')
