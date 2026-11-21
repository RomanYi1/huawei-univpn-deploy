# 便捷入口。所有目标都不需要 root，需要 root 的地方会提示你用 sudo。
SHELL := /bin/bash
PYTHON ?= python3

.PHONY: help check lint test-linux test-socks5 clean

help:
	@echo "make check        语法检查（shell / python）"
	@echo "make test-socks5  本地起一个 SOCKS5 做自测"
	@echo "make clean        清理临时产物"

check:
	@echo "== shell 语法 =="
	@for f in $$(find . -name '*.sh' -not -path './.git/*'); do \
		bash -n "$$f" || { echo "FAIL: $$f"; exit 1; }; \
		echo "  ok  $$f"; \
	done
	@echo "== python 语法 =="
	@for f in $$(find . -name '*.py' -not -path './.git/*'); do \
		$(PYTHON) -m py_compile "$$f" || { echo "FAIL: $$f"; exit 1; }; \
		echo "  ok  $$f"; \
	done
	@rm -rf __pycache__ */__pycache__
	@echo "全部通过"

test-socks5:
	@echo "在 127.0.0.1:11080 起 SOCKS5，然后用另一个终端测试："
	@echo "  curl -x socks5h://127.0.0.1:11080 https://www.example.com"
	$(PYTHON) macos/socks5.py --listen 127.0.0.1 --port 11080

clean:
	find . -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
	find . -name '*.pyc' -delete 2>/dev/null || true
	@echo "已清理"
