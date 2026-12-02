# VM test (Ubuntu 26.04)  

The container test shares the host kernel and has no systemd. This test boots a real Ubuntu 26.04 VM and checks what only a
full system shows: the template units under systemd, a real logind session, suspend/resume and reboot.  

Inside the VM, a 2G disk becomes `tester-zpool` with `tester-zpool/home/alice` and `tester-zpool/home/bob`. alice is logged in
over ssh for the whole run; bob never logs in and must be skipped.  

## Requirements  

- libvirt (`qemu:///system`) with the `default` NAT network  
- a host zpool with a dataset for VM disks (default `<pool>/libvirt`)  
- `virsh`, `qemu-img`, `genisoimage`, `curl`, `ssh`  

## Run  

```
HOSTPOOL=my-zpool zsh tests/vm/create-vm.zsh
zsh tests/vm/run-vm-test.zsh
HOSTPOOL=my-zpool zsh tests/vm/destroy-vm.zsh
```  

`create-vm.zsh` downloads the cloud image (sha256 verified) to `~/Downloads/ISO/Ubuntu/26.04/` (override with `IMG_DIR=`), makes
two thin-provisioned ZVOLs (`<pool>/libvirt/dczt-vm`, 20G, and `dczt-vm-data`, 2G) and boots with a cloud-init seed. Override with
`ZPARENT=` and `NAME=`.  

`run-vm-test.zsh` is meant for a fresh VM; destroy and recreate before running it again. The test ssh key and rendered files stay
in `tests/vm/.cache/` (gitignored).  
