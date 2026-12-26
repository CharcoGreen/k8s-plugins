# Use the same installer for both entry points.
.PHONY: install uninstall

install:
	bash ./run.sh -i

uninstall:
	bash ./run.sh -u
