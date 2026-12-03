obj-m += upm_mon.o

KDIR ?= $(HOME)/kernel-src/linux-$(shell uname -r)
PWD  := $(shell pwd)

all:
	$(MAKE) -C $(KDIR) M=$(PWD) KBUILD_MODPOST_WARN=1 modules

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean
