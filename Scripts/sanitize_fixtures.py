# Copies captured CLI output into the test fixtures folder, scrubbing
# the user's IP, access-token signatures and local scratch paths.
# Byte-exact otherwise (keeps \r).
import os, re, sys
src, dst, media = sys.argv[1], sys.argv[2], sys.argv[3]
for name in sorted(os.listdir(src)):
    if not name.endswith('.txt') or name.endswith('.exit.txt'):
        continue
    data = open(os.path.join(src, name), 'rb').read()
    if not data:
        continue  # skip empty stderr files
    data = data.replace(media.encode(), b'/tmp/td-fixtures')
    data = re.sub(rb'USER-IP="[^"]*"', b'USER-IP="203.0.113.1"', data)
    data = re.sub(rb'(DATA-ID="USER-IP",VALUE=")[^"]*"', rb'\g<1>203.0.113.1"', data)
    data = re.sub(rb'"signature":"[0-9a-f]+"', b'"signature":"REDACTED"', data)
    data = re.sub(rb'"value":"\{\\"authorization.*?\\"version\\":\d+\}"', b'"value":"REDACTED"', data)
    open(os.path.join(dst, name), 'wb').write(data)
    print(name, len(data))
