import subprocess
from pathlib import Path

debianContent = ''
desktopContent = ''
version = ''

with open('debian/debian.yaml', 'r') as f:
    debianContent = f.read()
with open('debian/gui/pica-comic.desktop', 'r') as f:
    desktopContent = f.read()
with open('pubspec.yaml', 'r') as f:
    version = str.split(str.split(f.read(), 'version: ')[1], '+')[0]

with open('debian/debian.yaml', 'w') as f:
    f.write(debianContent.replace('{{Version}}', version))
with open('debian/gui/pica-comic.desktop', 'w') as f:
    f.write(desktopContent.replace('{{Version}}', version))

try:
    subprocess.run(["flutter", "build", "linux"], check=True)
    subprocess.run([str(Path.home() / '.pub-cache/bin/flutter_to_debian')], check=True)
finally:
    with open('debian/debian.yaml', 'w') as f:
        f.write(debianContent)
    with open('debian/gui/pica-comic.desktop', 'w') as f:
        f.write(desktopContent)
