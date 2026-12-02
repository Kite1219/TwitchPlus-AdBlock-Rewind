from pathlib import Path
import copy, hashlib, json, plistlib, struct, zipfile

base = Path('TwitchPlus-v1.5.ipa')
output = Path('TwitchPlus-v1.5-Standard-unsigned.ipa')
base_sha = hashlib.sha256(base.read_bytes()).hexdigest()
assert base_sha == '4696b3c3b7026cc52332a51f56900d699fed3ce2b133a7ada4d78ee819eeb07a'
root = 'Payload/Twitch.app/'
main, plist, lib = [root + name for name in ('Twitch', 'Info.plist', 'Frameworks/TwitchAdBlock.dylib')]
with zipfile.ZipFile(base) as original:
    assert original.testzip() is None
    binary = bytearray(original.read(main))
    assert struct.unpack_from('<II', binary) == (0xfeedfacf, 0x100000c)
    count, size = struct.unpack_from('<II', binary, 16)
    cursor = 32
    fields = []
    for _ in range(count):
        cmd, length = struct.unpack_from('<II', binary, cursor)
        assert length >= 8 and cursor + length <= 32 + size
        if cmd == 0x32:
            platform, minos, sdk = struct.unpack_from('<III', binary, cursor + 8)
            assert platform == 2 and sdk == 0x1b0100
            fields.append(cursor + 16)
        cursor += length
    assert cursor == 32 + size and len(fields) == 1
    struct.pack_into('<I', binary, fields[0], 0x1a0500)

    info = plistlib.loads(original.read(plist))
    assert info['DTSDKName'] == 'iphoneos27.1' and info['DTPlatformVersion'] == '27.1'
    assert info['UIDesignRequiresCompatibility'] is False
    info.update(DTSDKName='iphoneos26.5', DTPlatformVersion='26.5', UIDesignRequiresCompatibility=True)
    info.pop('TwitchPlusDuoWindowExperiment', None)

    helper = Path('development/build/TwitchAdBlock.dylib').read_bytes()
    assert b'TwitchPlusCompactWidePhone' not in helper and b'IVSPlayerURLSessionDelegate' in helper
    changes = {main: bytes(binary), plist: plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False), lib: helper}
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED, allowZip64=False) as out:
        for entry in original.infolist():
            out.writestr(copy.copy(entry), changes[entry.filename] if entry.filename in changes else original.read(entry))
    with zipfile.ZipFile(output) as out:
        assert out.testzip() is None and out.namelist() == original.namelist()
        for name in out.namelist():
            assert out.read(name) == (changes[name] if name in changes else original.read(name)), name
        for name in ('NativeRewind', 'NativeChat', 'ForcedFollow'):
            assert root + 'Frameworks/' + name + '.dylib' in out.namelist()
report = dict(baseSHA256=base_sha, ipaSHA256=hashlib.sha256(output.read_bytes()).hexdigest(), changedMembers=list(changes),
              allOtherMembersByteIdentical=True, restoredAdvertisedSDK='26.5', zipCRC='passed', physicalDeviceTested=False)
Path('TwitchPlus-v1.5-Standard.validation.json').write_text(json.dumps(report, indent=2) + '\n')
print(report)
