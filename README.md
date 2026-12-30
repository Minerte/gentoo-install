# gentoo-install

This is script is only tested with amd64-minimal.iso. Also it is a opinionated installation script, but the code can be change to your's liking. 

# USAGE

```
git clone "https://github.com/Minerte/gentoo-install"
cd gentoo-install
nano gentoo.conf
./install
```

*Tips*
You might want to disable the IGPU_PASSTHROUGH variable. This variable exist in gentoo.conf and main.sh in kernel_install function.
