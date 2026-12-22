---
name: codebase-memory-gate
description: Mandatory structural codebase discovery before any code task. Use codebase-memory-mcp to check MCP connectivity/coverage and query symbols, architecture, relationships, or impact before source search/read. If the repo has no graph yet, run index_repository once; the watcher keeps indexed repos fresh.
---

# Codebase Memory Gate

Áp dụng cho mọi task có đọc hoặc sửa code.

## Contract

1. Xác định absolute repository root.
2. Kiểm tra `codebase-memory-mcp` đã Connected.
3. Kiểm tra repo đã có graph (`list_projects`). Repo đã index thì watcher (`auto_watch`) tự cập nhật theo thay đổi, không cần re-index sau mỗi lần sửa code.
4. Repo chưa có graph → chạy `index_repository` **một lần** cho đúng repo của task rồi chờ xong. `auto_index` cố ý tắt (tránh index lại mỗi session làm đầy CPU). Graph thiếu/lệch so với source → tin source, rồi `index_repository` lại repo đó.
5. Query graph phù hợp với task, tối thiểu một query trước khi dùng `rg`/`ast-grep` để lần theo code.
6. Dùng graph để định vị area/symbol/file/relationship/impact.
7. Đọc source và test thật để xác minh graph evidence.
8. Nếu MCP/index/coverage không usable: **BLOCKED**. Không âm thầm fallback để bỏ qua gate.

## Query routing

- symbol/class/function/module → `search_graph`
- caller/callee → `trace_path`
- architecture/area → `get_architecture`
- known file declarations → `get_file_outline`
- current diff impact → `detect_changes`
- multi-hop relationship → `query_graph`

Graph không phải source of truth. Không kết luận behavior chỉ từ graph.

## Completion evidence

Report phải có:

```text
Codebase Memory:
- Indexed: PASS
- Query: <tool/query>
- Discovered: <area/symbols/relationships>
```

Task chưa có evidence này thì chưa qua Codebase Memory Gate.
