"""Legacy local recognizer packaging only. USB microphone builds do not use ESP-SR."""
from hashlib import sha256
from pathlib import Path
from struct import pack
import sys
from urllib.request import urlretrieve
from zipfile import ZipFile

# The 4.0.0 core ships the speech engine but omits the model distribution.
SOURCE = 'https://components-file.espressif.com/components/espressif/esp-sr/2.6.2/espressif__esp-sr-v2.6.2.zip'
CHECKSUM = '215cebbab0d4017952f8ab1e75a50a961dc7206c4ba6ec042b14597dd8c38a58'
DIRECTORIES = ('multinet_model/mn7_en', 'multinet_model/fst')


def pack_models(archive):
    if not archive.exists():
        urlretrieve(SOURCE, archive)
    if sha256(archive.read_bytes()).hexdigest() != CHECKSUM:
        sys.exit('Invalid ESP-SR archive checksum. Remove the cached zip and retry.')
    models = {}
    with ZipFile(archive) as source:
        for directory in DIRECTORIES:
            prefix = 'model/' + directory + '/'
            files = {f[len(prefix):]: source.read(f) for f in sorted(source.namelist())
                     if f.startswith(prefix) and not f.endswith('/')}
            if not files:
                sys.exit('Missing speech files in ' + directory)
            models[Path(directory).name] = files

    # ESP-SR packed model format. Each file entry references an absolute
    # offset from the beginning of the model partition (not from flash 0).
    base = 4 + sum(36 + 40 * len(files) for files in models.values())
    index = bytearray(pack('<I', len(models)))
    data = bytearray()
    for model, files in models.items():
        index += pack('<32sI', model.encode(), len(files))
        for name, content in files.items():
            index += pack('<32sII', name.encode(), base + len(data), len(content))
            data += content
    return index + data


if __name__ == '__main__':
    build = Path(sys.argv[1])
    models = pack_models(build / 'esp-sr.zip')
    if len(models) > 0x3a0000:
        sys.exit('Models exceed model partition')
    (build / 'srmodels.bin').write_bytes(models)
    print(len(models), 'model bytes')
