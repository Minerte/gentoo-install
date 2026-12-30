# gentoo-install

This is script is only tested with amd64-minimal.iso. Also it is a opinionated installation script, but the code can be change to your's liking. 

```
git clone "https://github.com/Minerte/gentoo-install"
```

After git clone you just cd to gentoo-install directory and change the gentoo.conf. Do not forget to change the "I_HAVE_READ_AND_EDITED_THE_CONFIG_PROPERLY" variable to "true" or the script will not work, also you might want to turn off IGPU_PASSTHROUGH="no". After that you can execute:

```
./install
```
