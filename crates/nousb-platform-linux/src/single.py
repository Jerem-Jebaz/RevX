"""Ubuntu-only helper, embedded and launched with python -I."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

GIB = 1 << 30
SPACE = 10 * GIB
WORK = Path('/var/lib/revx-single')
RAM = Path('/run/initramfs')
WIM = shutil.which('wimlib-imagex')
WIM_ENV = dict(os.environ)
os.environ.clear()
os.environ.update(PATH='/usr/sbin:/usr/bin:/sbin:/bin', LC_ALL='C')
os.umask(0o077)


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def run(*args, **kwargs):
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE, **kwargs)
    require(result.returncode == 0, f'{args[0]} failed. {result.stdout[-500:]}')
    return result.stdout.strip()


def inspect(iso):
    require(os.geteuid() == 0 and Path('/run/systemd/system').exists()
            and 'ID=ubuntu' in Path('/etc/os-release').read_text().splitlines(), 'Requires elevated Ubuntu with systemd.')
    require(not RAM.is_symlink() and not RAM.is_mount() and not WORK.exists()
            and (not RAM.exists() or all(f.name in ('fsck.log','fsck.root','fsck-root') for f in RAM.iterdir())),
            'An existing shutdown environment or previous resize needs review.')
    require(run('findmnt', '-nro', 'FSTYPE', '-T', '/run') == 'tmpfs', 'Expected tmpfs /run.')
    require(WIM and all(shutil.which(tool) for tool in TOOLS + ['mkfs.fat', 'sfdisk', 'systemctl']),
            'Missing Windows media or filesystem tools.')
    require(iso.is_file() and iso.stat().st_size < SPACE - GIB, 'Requires a local Windows ISO below 9 GiB.')
    root = run('findmnt', '-nro', 'SOURCE', '/')
    disk = '/dev/' + run('lsblk', '-ndo', 'PKNAME', root)
    require(re.fullmatch('/dev/(sd[a-z]|nvme[0-9]+n[0-9]+)', disk), 'Requires plain SATA or NVMe storage.')
    prefix = disk + ('p' if disk[-1].isdigit() else '')
    require(root == prefix + '2' and run('findmnt', '-nro', 'FSTYPE', '/') == 'ext4'
            and run('findmnt', '-nro', 'SOURCE', '/boot/efi') == prefix + '1',
            'Expected an EFI partition followed by a plain ext4 Ubuntu root.')
    disks = run('lsblk', '-dnpo', 'NAME,TYPE').splitlines()
    require([line.split()[0] for line in disks if line.split()[-1] == 'disk'] == [disk]
            and run('lsblk', '-ndo', 'RM,RO', disk).split() == ['0','0'], 'Requires one fixed writable disk.')
    table = json.loads(run('sfdisk', '--json', disk))['partitiontable']
    parts = table['partitions']
    require(table['label'] == 'gpt' and table['sectorsize'] == 512 and len(parts) == 2
            and parts[0]['node'] == prefix+'1' and parts[1]['node'] == root
            and parts[0]['type'].upper() == 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'
            and parts[1]['type'].upper() == '0FC63DAF-8483-4772-8E79-3D69D8477DE4',
            'Unsupported GPT layout.')
    run('sfdisk', '--verify', disk)
    part = parts[1]
    require(part['size'] % 2048 == 0 and part['start'] % 2048 == 0 and part['size']*512 >= 40*GIB
            and shutil.disk_usage('/').free >= 24*GIB and os.stat('/var/lib').st_dev == os.stat('/').st_dev,
            'Need aligned ext4, at least 40 GiB total and 24 GiB available on root.')
    require(re.search(r'Block size:\s+4096\b', run('tune2fs', '-l', root)), 'Expected 4 KiB ext4.')
    fw = run('efibootmgr')
    require('BootNext:' not in fw and 'RevX Setup' not in fw and 'BootOrder:' in fw, 'Pending or conflicting EFI selection.')
    layout = run('sfdisk','--dump',disk)
    token = hashlib.sha256(layout.encode()).hexdigest()[:10].upper()
    return f'SHRINK {root} BY 10 GIB {token} AND BOOT ONCE INTO windows-11', layout, part, disk, prefix+'3', fw


def build_media(iso, image):
    with image.open('xb') as out:
        out.truncate(SPACE)
    run('mkfs.fat','-F','32','-n','REVXSETUP',image)
    source, dest = WORK/'iso', WORK/'media'
    source.mkdir()
    dest.mkdir()
    run('mount','-t','udf','-o','loop,ro,nodev,nosuid,noexec',iso,source)
    try:
        run('mount','-t','vfat','-o','loop,nodev,nosuid,noexec',image,dest)
        try:
            for path in source.rglob('*'):
                rel = path.relative_to(source)
                target = dest/rel
                require(not path.is_symlink(), 'Unexpected link in installer.')
                if path.is_dir():
                    target.mkdir(exist_ok=True)
                elif str(rel).lower() == 'sources/install.wim' and path.stat().st_size >= 4*GIB:
                    run(WIM,'split',path,target.with_suffix('.swm'),'3800',env=WIM_ENV)
                else:
                    require(path.is_file(), 'Unexpected installer file type.')
                    shutil.copyfile(path,target)
                    run('cmp',path,target)
            for name in ['efi/boot/bootx64.efi','efi/microsoft/boot/bcd','sources/boot.wim','boot/boot.sdi','setup.exe']:
                require((dest/name).is_file(), f'Missing {name}')
            install = next((dest/'sources'/('install.'+ext) for ext in ['swm','wim','esd']
                            if (dest/'sources'/('install.'+ext)).is_file()),None)
            require(install, 'Missing Windows installation payload.')
            refs = ['--ref='+str(dest/'sources/install*.swm')] if install.suffix == '.swm' else []
            run(WIM,'verify',install,*refs,env=WIM_ENV)
        finally:
            run('umount',dest)
    finally:
        run('umount',source)


TOOLS = 'bash ls tr busybox mount umount sfdisk blkid blockdev efibootmgr e2fsck resize2fs tune2fs cmp sha256sum dd sync grep awk sed cut cat sleep mkdir'.split()


def arm(iso, confirmation, script):
    phrase, layout, part, disk, target, firmware = inspect(iso)
    require(confirmation == phrase + ' AND RESTART', 'Disk changed since confirmation.')
    WORK.mkdir(mode=0o700)
    image = WORK/'setup.img'
    try:
        (WORK/'original.gpt').write_text(layout+'\n')
        (WORK/'firmware').write_text(firmware+'\n')
        build_media(iso,image)
        require(run('sfdisk','--dump',disk)==layout and shutil.disk_usage('/').free >= 13*GIB,
                'Layout or available space changed.')
        size = part['size'] - SPACE//512
        start = part['start'] + size
        new_id = str(uuid.uuid4())
        updated, count = re.subn(r'(^'+re.escape(part['node'])+r'\s*:.*?size=\s*)'+str(part['size'])+r'\b',
                                 lambda m:m[1]+str(size),layout,flags=re.M)
        require(count==1,'Unexpected GPT dump.')
        updated += f'\n{target} : start={start}, size={SPACE//512}, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, uuid={new_id}\n'
        run('sfdisk','--no-act','--no-reread',disk,input=updated)
        (WORK/'planned.gpt').write_text(updated)
        stage = Path(tempfile.mkdtemp(dir='/run'))
        try:
            for directory in ['dev','sys','proc','mnt','run','tmp','oldroot','etc']:
                (stage/directory).mkdir()
            (stage/'etc/mtab').symlink_to('/proc/mounts')
            for tool in TOOLS:
                binary = shutil.which(tool)
                run('cp','-L','--parents',binary,stage)
                libs = subprocess.run(['ldd',binary],text=True,capture_output=True).stdout
                for lib in re.findall(r'(/[^\s]+) \(',libs):
                    run('cp','-L','--parents',lib,stage)
            for name in ['bin','sbin']:
                if not (stage/name).exists():
                    (stage/name).symlink_to('usr/'+name)
            (stage/'original').write_text(layout+'\n')
            (stage/'planned').write_text(updated)
            digest = run('sha256sum',image).split()[0]
            args = [disk,part['node'],target,size,start,new_id,digest]
            require(run('sfdisk','--dump',disk)==layout and 'BootNext:' not in run('efibootmgr'), 'Disk or firmware changed.')
            (stage/'shutdown').write_text(script.replace('#PARAMETERS','set -- "$1" '+' '.join(map(str,args))))
            (stage/'shutdown').chmod(0o700)
            RAM.mkdir(mode=0o700,exist_ok=True)
            require(not RAM.is_mount() and not RAM.is_symlink() and
                    all(f.name in ('fsck.log','fsck.root','fsck-root') for f in RAM.iterdir()),'Shutdown environment changed.')
            os.sync()
            run('mount','--bind',stage,RAM)
            try:
                run('mount','-o','remount,bind,exec,nosuid,nodev',RAM)
                run('chroot',RAM,'/shutdown','test')
                run('systemctl','reboot')
            except BaseException:
                run('umount',RAM)
                raise
            # The bind mount shares the directory contents until shutdown.
        except BaseException:
            shutil.rmtree(stage)
            raise
    except BaseException:
        if not os.path.ismount(WORK/'iso') and not os.path.ismount(WORK/'media'):
            shutil.rmtree(WORK)
        raise


if __name__ == '__main__':
    source = Path(sys.argv[1]).resolve()
    if len(sys.argv)==2:
        print(inspect(source)[0])
    else:
        arm(source,sys.argv[2],sys.argv[3])
