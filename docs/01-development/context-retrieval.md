# Context Retrieval

Mục tiêu: giúp agent lấy **đúng context, đủ context, ít context thừa** cho task hiện tại.

Đây là policy mặc định sau khi project đã bootstrap.

## Retrieval order

~~~text
docs/README.md
↓
docs/00-overview/codebase-map.md
↓
**Codebase Memory Gate — bắt buộc cho code task**
↓
module/domain docs liên quan
↓
standards / commands / testing cần cho task
↓
**Mọi code task:**
→ codebase-memory-mcp: kiểm tra/index repo
→ `search_graph` / `trace_path` / `get_architecture` / query phù hợp
→ xác định area/symbol/dependency/impact
→ sau đó mới đọc source/test

Sau khi graph đã route đúng:
→ biết file/path rồi? → đọc trực tiếp
→ cần text literal/config/non-code? → targeted `rg`
→ cần structural pattern ngoài graph? → `ast-grep`
→ graph coverage chưa đủ → BLOCKED; sửa/re-index MCP trước khi tiếp tục
   ↓
   output/log/RAG/result quá lớn và noisy?
   → Headroom MCP nếu đã Connected; retrieve original khi cần exact evidence
   ↓
   đọc source + tests liên quan
   ↓
   vẫn thiếu evidence?
   → broaden search
   ↓
   câu hỏi lịch sử?
   → Git history
~~~

Không load context chỉ để "hiểu thêm".

Mỗi lần search/read phải phục vụ một câu hỏi cụ thể của task.

## Ground truth

~~~text
CODEBASE-MAP / docs
→ navigation + durable knowledge

Search / graph / MCP
→ retrieval accelerator

Source / tests / config hiện tại
→ ground truth
~~~

Nếu docs hoặc graph stale, sửa knowledge/index theo source hiện tại.

## Mandatory profile

Dùng mặc định cho mọi project:

- đọc CODEBASE-MAP;
- **mọi code task phải qua Codebase Memory Gate trước source search/read**;
- đọc file trực tiếp khi đã biết path;
- targeted text search, ưu tiên `rg` nếu có;
- chỉ broaden search khi evidence chưa đủ;
- Git history không nằm trong default path;
- giữ Tool Search của Claude Code bật;
- task độc lập mới → `/clear` sau khi Knowledge Sync;
- cùng task nhưng context lớn → `/compact`;
- investigation lớn có thể đưa sang subagent context riêng.

Không được bỏ qua MCP Gate cho code task.

## Graph profile

Các query graph được dùng cho **mọi code task**; với repository lớn/legacy/monorepo hoặc cross-module navigation khó thì tăng độ sâu:

- `ast-grep` cho structural search khi text search không đủ;
- `codebase-memory-mcp` cho symbol, caller/callee, dependency, impact/blast radius, architecture overview.

MCP không còn optional trong code-task workflow. Nếu MCP lỗi/chưa index/chưa Connected, task code phải `BLOCKED` và sửa MCP/index trước.

## BOOTSTRAP / SNAPSHOT profile

`Repomix` có thể dùng khi cần:

- bootstrap/snapshot repository;
- handoff một phần codebase;
- external repo analysis;
- tạo context package có giới hạn.

Không pack toàn repository cho mọi task.

## ripgrep

Default text search.

Phù hợp khi biết:

- symbol/name/domain term;
- string/config key;
- file extension/path pattern.

Ví dụ:

~~~bash
rg "ContractStatus" src
rg "ma_vt" Database App_Data
~~~

Text search chỉ là retrieval bổ sung sau Codebase Memory Gate; không được dùng nó để bỏ qua graph.

## ast-grep

Dùng khi cần structural/syntax-aware search.

Ví dụ phù hợp:

- tìm mọi call theo AST;
- tìm một pattern API usage;
- refactor theo cấu trúc syntax.

Không ép dùng cho SQL/XML nếu text search/source read đơn giản hơn.

## codebase-memory-mcp

Optional local MCP/code-intelligence layer cho codebase lớn.

Profile UI/index/resource đầy đủ: `docs/01-development/codebase-intelligence.md`.

Dùng khi cần:

- symbol discovery;
- callers/callees;
- dependency navigation;
- impact analysis;
- cross-module architecture;
- codebase overview.

Không dùng graph để thay việc đọc logic source thật.

Nếu project bật tool này, verify trong Claude Code bằng:

~~~text
/mcp
~~~

Nếu không Connected, task code là `BLOCKED`; không fallback để tiếp tục implementation.

## SQL Server / Legacy SQL / XML / DSL

Với SQL Server:

- SQL source/migration/SP trong Git vẫn là implementation ground truth;
- nếu project đã cấu hình SQL MCP an toàn, có thể dùng runtime DB evidence để reproduce/diagnose;
- ưu tiên test/dev database + read-only role + allowlist entity;
- không dùng SQL MCP để tự ý sửa production/DDL/data;
- profile chi tiết: `docs/01-development/sql-server-mcp.md`.

Với SQL stored procedure, XML metadata/controller, generated/vendor code hoặc DSL:

- vẫn qua Codebase Memory Gate trước;
- sau graph mới dùng targeted search/read;
- chỉ dùng graph/AST sâu hơn khi tool thực sự hiểu file type đó đủ tốt.

Không giả định tool coverage = repository coverage.

## Git history

Chỉ dùng khi task hỏi hoặc thực sự cần historical evidence, ví dụ:

- tại sao API/design tồn tại;
- regression bắt đầu từ commit nào;
- behavior đổi ở đâu;
- compatibility/migration decision xuất phát từ đâu.

Không đọc commit history rộng chỉ để "hiểu codebase".

## Session hygiene

Sau task hoàn tất:

~~~text
Verify
→ Knowledge Sync
→ task độc lập tiếp theo
→ /clear
~~~

Nếu vẫn cùng task nhưng context dài:

~~~text
/compact
~~~

Không kéo một chat qua nhiều task độc lập chỉ để agent nhớ project; durable knowledge phải nằm trong repository.

## Escalation rule

Code task retrieval order:

~~~text
Codebase Memory Gate
→ graph query
→ source/test
→ targeted text search nếu cần
→ ast-grep nếu cần
→ broaden search nếu evidence chưa đủ
→ history nếu cần historical evidence
~~~

Mục tiêu là giảm rediscovery/context rác mà không giảm correctness.


## Machine tooling

Team có thể setup tool một lần trên mỗi máy từ repository AI-DEV-OS:

~~~powershell
powershell -ExecutionPolicy Bypass -File .\tools\setup-ai-dev-machine.ps1
~~~

Script này nằm ở **AI-DEV-OS source**, không copy vào product repository.

Sau setup, các tool có thể sẵn sàng trên mọi repo của máy:

- `ripgrep`;
- `ast-grep`;
- `Repomix`;
- `codebase-memory-mcp` qua Claude MCP user-scope.

Có tool sẵn **không còn là cài cho có**. `codebase-memory-mcp` là dependency của Codebase Memory Gate và phải được dùng trong mọi code task.

Trước mỗi code task ở repo mới, xác nhận MCP Connected; repo chưa có graph thì chạy `index_repository` một lần (`auto_index` cố ý tắt). Repo đã index được watcher tự cập nhật, không cần re-index sau mỗi lần sửa code; nếu index/watcher không usable thì repair theo hướng dẫn hoặc BLOCKED.


## Output compression

Khi output/log/RAG/file result lớn làm loãng context, có thể dùng Headroom MCP on-demand.

Rule:

```text
compress
→ reasoning
→ finding cần exact evidence?
→ retrieve original
```

Không dùng compressed output làm bằng chứng duy nhất cho security/data-destructive decision.

Chi tiết: `docs/01-development/context-compression.md`.
