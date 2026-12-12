.PHONY: srpm
srpm:
	set -eu; \
	package=$$(rpmspec -q --srpm --qf '%{NAME}-%{VERSION}' "$(spec)"); \
	directory=$$(mktemp -d); \
	trap 'rm -rf -- "$$directory"' EXIT; \
	mkdir -p "$$directory/SOURCES" "$(outdir)"; \
	tar --transform="s,^,$$package/," -czf "$$directory/SOURCES/$$package.tar.gz" \
		LICENSE printer.png fedora/README.md fedora/*.py fedora/*.desktop fedora/*.metainfo.xml fedora/*.spec; \
	rpmbuild -bs --define "_topdir $$directory" --define "_srcrpmdir $(abspath $(outdir))" "$(spec)"
