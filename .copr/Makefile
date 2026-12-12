.PHONY: srpm
srpm:
	set -eu; \
	package=$$(rpmspec -q --srpm --qf '%{NAME}-%{VERSION}' "$(spec)"); \
	directory=$$(mktemp -d); \
	trap 'rm -rf -- "$$directory"' EXIT; \
	mkdir -p "$$directory/SOURCES" "$(outdir)"; \
	git archive --format=tar.gz --prefix="$$package/" -o "$$directory/SOURCES/$$package.tar.gz" HEAD; \
	rpmbuild -bs --define "_topdir $$directory" --define "_srcrpmdir $(abspath $(outdir))" "$(spec)"
