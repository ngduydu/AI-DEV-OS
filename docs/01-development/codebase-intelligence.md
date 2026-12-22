# Codebase Intelligence

Mục tiêu: dùng `codebase-memory-mcp` làm **lớp code intelligence bắt buộc cho mọi code task**, cho cả AI và developer; task lớn/legacy/cross-module có thể khai thác graph sâu hơn.

## Dùng để làm gì?

AI có thể dùng graph thay cho việc mở hàng loạt file khi cần:

- function/class/symbol nằm ở đâu;
- caller/callee của một function;
- function nào đang được dùng bởi file/module nào;
- dependency direction;
- route/entry point;
- impact/blast radius của một thay đổi;
- cross-module/cross-service relationship;
- dead-code candidate;
- architecture overview.

Graph là retrieval accelerator. Source/test hiện tại vẫn là ground truth cuối cùng.

## Codebase Memory Gate — bắt buộc

Mọi code task phải có ít nhất một truy vấn graph trước khi inspect code bằng text search hoặc lần theo file thủ công.

Nếu câu hỏi là kiểu:

~~~text
function này được gọi ở đâu?
đổi method này ảnh hưởng chỗ nào?
module này phụ thuộc module nào?
route này đi qua những function nào?
cho tôi sơ đồ area này
~~~

và MCP đã Connected + repo đã index:

~~~text
codebase-memory graph
→ mở đúng source/test liên quan
→ verify conclusion
~~~

Không grep/read hàng chục file trước nếu graph đã trả lời đúng câu hỏi structural.

Nếu graph stale/coverage thiếu:

~~~text
re-index / kiểm tra coverage
→ query lại
→ nếu vẫn thiếu → BLOCKED
~~~

Không fallback âm thầm sang `rg` để bỏ qua gate.

## Graph UI cho người

Built-in UI có thể mở trực tiếp:

~~~powershell
codebase-memory-mcp --ui=true --port=9749
~~~

Sau đó mở:

~~~text
http://localhost:9749
~~~

UI dùng để xem trực quan graph, module, function/class, call relationship và các liên kết mà index đã phát hiện.

UI là công cụ khám phá/review, không thay code review hoặc source.

## Index policy

Không auto-index mọi repository trên máy.

### Profile chuẩn — khuyến nghị

~~~text
auto_index = false
auto_watch = true
watcher_enabled = true
~~~

Ý nghĩa:

- **repo chưa có graph:** AI chạy `index_repository` **một lần** cho repo của task (Codebase Memory Gate bước 4);
- **repo đã có graph:** watcher theo dõi thay đổi và tự cập nhật graph; developer/AI **không phải nhớ re-index** sau mỗi lần tạo/sửa code;
- graph vẫn chỉ là bản đồ; source/test thật là ground truth. Graph thiếu/lệch so với source → tin source, rồi re-index repo đó.

Vì sao **không** bật `auto_index`: bật thì mỗi session mới tự index lại repo. Repo lớn (20k+ file, ví dụ thư mục stored procedure) hay bị ép index toàn bộ (`incremental.force_full reason=semantic_manifest_changed`), 16 luồng chiếm gần hết CPU vài phút; nhiều session song song thì lặp lại liên tục. Watcher đã đủ giữ graph mới.

Kiểm tra config:

~~~powershell
codebase-memory-mcp config list
~~~

`tools/setup-ai-dev-machine.ps1` tự đặt profile này (luôn tắt `auto_index`, chỉ bổ sung watcher nếu chưa có).

### Profile ít tài nguyên

Máy yếu hoặc làm nhiều repo song song:

~~~powershell
codebase-memory-mcp config set auto_watch false
~~~

Khi cần graph, index/re-index thủ công.

Muốn tắt hẳn background watcher:

~~~powershell
codebase-memory-mcp config set watcher_enabled false
codebase-memory-mcp daemon stop
~~~

Lần session sau daemon sẽ khởi động không có watcher.

Khi cần bật lại:

~~~powershell
codebase-memory-mcp config set watcher_enabled true
codebase-memory-mcp config set auto_watch true
codebase-memory-mcp daemon stop
~~~

## Resource rule

Không đánh đổi máy dev chỉ để graph luôn "fresh".

Ưu tiên:

~~~text
repo lớn/đang làm active
→ index + watcher nếu hữu ích

repo nhỏ/task cục bộ
→ vẫn query graph trước; sau đó direct read / rg cho evidence cụ thể

nhiều repo hoặc máy thiếu RAM/CPU
→ low-resource profile
→ manual index khi cần
~~~

Nếu indexing/watcher gây CPU/RAM/disk đáng kể, giảm profile trước; không tắt toàn bộ AI-DEV-OS retrieval.

## Security

`codebase-memory-mcp` đọc source và lưu graph/cache local.

- không index thư mục chứa credential/secret cố ý;
- có thể dùng `CBM_ALLOWED_ROOT` để giới hạn root được index;
- không dùng graph output để suy ra secret/credential;
- không coi graph stale là source of truth;
- index/cache không được commit vào product repository.

## AI + human workflow

~~~text
AI cần hiểu structural relationship
→ query graph

Human muốn nhìn kiến trúc/call graph
→ mở UI

Cả hai cần xác nhận logic thật
→ mở source/test

Knowledge bền vững mới
→ Knowledge Sync
~~~
