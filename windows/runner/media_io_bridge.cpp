#include "media_io_bridge.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <winhttp.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using MethodCall = flutter::MethodCall<EncodableValue>;
using MethodResult = flutter::MethodResult<EncodableValue>;

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) {
    return {};
  }
  const int size = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), nullptr, 0);
  if (size <= 0) {
    return {};
  }
  std::wstring result(static_cast<size_t>(size), L'\0');
  if (MultiByteToWideChar(
          CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
          static_cast<int>(text.size()), result.data(), size) != size) {
    return {};
  }
  return result;
}

const EncodableValue* MapValue(
    const EncodableMap* map, const std::string& key) {
  if (map == nullptr) {
    return nullptr;
  }
  const auto found = map->find(EncodableValue(key));
  return found == map->end() ? nullptr : &found->second;
}

std::string StringValue(
    const EncodableMap* map, const std::string& key) {
  const auto* value = MapValue(map, key);
  if (value == nullptr) {
    return {};
  }
  const auto* text = std::get_if<std::string>(value);
  return text == nullptr ? std::string() : *text;
}

int64_t IntValue(
    const EncodableMap* map, const std::string& key, int64_t fallback = 0) {
  const auto* value = MapValue(map, key);
  if (value == nullptr) {
    return fallback;
  }
  if (const auto* number = std::get_if<int64_t>(value)) {
    return *number;
  }
  if (const auto* number = std::get_if<int32_t>(value)) {
    return *number;
  }
  return fallback;
}

std::unordered_map<std::string, std::string> StringMapValue(
    const EncodableMap* map, const std::string& key) {
  std::unordered_map<std::string, std::string> result;
  const auto* value = MapValue(map, key);
  if (value == nullptr) {
    return result;
  }
  const auto* encoded_map = std::get_if<EncodableMap>(value);
  if (encoded_map == nullptr) {
    return result;
  }
  for (const auto& entry : *encoded_map) {
    const auto* header_name = std::get_if<std::string>(&entry.first);
    const auto* header_value = std::get_if<std::string>(&entry.second);
    if (header_name != nullptr && header_value != nullptr) {
      result.emplace(*header_name, *header_value);
    }
  }
  return result;
}

std::string WinHttpError(const char* operation, DWORD error) {
  return std::string(operation) + " failed (Win32 " +
         std::to_string(error) + ")";
}

bool FileLength(const std::wstring& path, uint64_t* length) {
  WIN32_FILE_ATTRIBUTE_DATA data{};
  if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &data)) {
    if (GetLastError() == ERROR_FILE_NOT_FOUND ||
        GetLastError() == ERROR_PATH_NOT_FOUND) {
      *length = 0;
      return true;
    }
    return false;
  }
  ULARGE_INTEGER size{};
  size.HighPart = data.nFileSizeHigh;
  size.LowPart = data.nFileSizeLow;
  *length = size.QuadPart;
  return true;
}

bool EnsureParentDirectory(const std::wstring& path) {
  std::error_code error;
  const auto parent = std::filesystem::path(path).parent_path();
  if (parent.empty()) {
    return true;
  }
  std::filesystem::create_directories(parent, error);
  return !error;
}

bool QueryNumericHeader(
    HINTERNET request, DWORD query, DWORD* value) {
  DWORD size = sizeof(*value);
  return WinHttpQueryHeaders(
             request, query | WINHTTP_QUERY_FLAG_NUMBER,
             WINHTTP_HEADER_NAME_BY_INDEX, value, &size,
             WINHTTP_NO_HEADER_INDEX) != FALSE;
}

std::wstring QueryStringHeader(HINTERNET request, DWORD query) {
  DWORD size = 0;
  WinHttpQueryHeaders(
      request, query, WINHTTP_HEADER_NAME_BY_INDEX, nullptr, &size,
      WINHTTP_NO_HEADER_INDEX);
  if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || size < sizeof(wchar_t)) {
    return {};
  }
  std::vector<wchar_t> buffer(size / sizeof(wchar_t));
  if (!WinHttpQueryHeaders(
          request, query, WINHTTP_HEADER_NAME_BY_INDEX, buffer.data(), &size,
          WINHTTP_NO_HEADER_INDEX)) {
    return {};
  }
  return std::wstring(buffer.data());
}

int64_t ParseUnsigned(const std::wstring& text) {
  if (text.empty()) {
    return -1;
  }
  wchar_t* end = nullptr;
  const unsigned long long value = wcstoull(text.c_str(), &end, 10);
  if (end == text.c_str() || *end != L'\0' ||
      value > static_cast<unsigned long long>(INT64_MAX)) {
    return -1;
  }
  return static_cast<int64_t>(value);
}

int64_t ExpectedLengthFromResponse(
    HINTERNET request, uint64_t existing_bytes) {
  const auto content_range =
      QueryStringHeader(request, WINHTTP_QUERY_CONTENT_RANGE);
  const auto slash = content_range.rfind(L'/');
  if (slash != std::wstring::npos && slash + 1 < content_range.size()) {
    const auto total = ParseUnsigned(content_range.substr(slash + 1));
    if (total >= 0) {
      return total;
    }
  }
  const auto content_length =
      ParseUnsigned(QueryStringHeader(request, WINHTTP_QUERY_CONTENT_LENGTH));
  if (content_length < 0 ||
      existing_bytes > static_cast<uint64_t>(INT64_MAX - content_length)) {
    return -1;
  }
  return static_cast<int64_t>(existing_bytes) + content_length;
}

std::string StrongTag(HINTERNET request) {
  auto tag = QueryStringHeader(request, WINHTTP_QUERY_ETAG);
  if (tag.size() < 2 || tag.front() != L'"' || tag.back() != L'"') return {};
  for (size_t i = 1; i + 1 < tag.size(); ++i) {
    if (tag[i] < 33 || tag[i] > 126 || tag[i] == L'"') return {};
  }
  std::string ascii;
  for (wchar_t ch : tag) ascii.push_back(static_cast<char>(ch));
  return ascii;
}

bool IdentityEncoding(HINTERNET request) {
  const auto coding = QueryStringHeader(request, WINHTTP_QUERY_CONTENT_ENCODING);
  return coding.empty() || _wcsicmp(coding.c_str(), L"identity") == 0;
}

bool MatchesRange(HINTERNET request, uint64_t start, uint64_t end,
                  uint64_t total) {
  if (end <= start || end > total) return false;
  const auto expected = L"bytes " + std::to_wstring(start) + L"-" +
      std::to_wstring(end - 1) + L"/" + std::to_wstring(total);
  const auto actual = QueryStringHeader(request, WINHTTP_QUERY_CONTENT_RANGE);
  const auto length = QueryStringHeader(request, WINHTTP_QUERY_CONTENT_LENGTH);
  return _wcsicmp(actual.c_str(), expected.c_str()) == 0 &&
      (length.empty() || ParseUnsigned(length) == static_cast<int64_t>(end - start));
}

struct ParsedUrl {
  std::wstring host;
  std::wstring path;
  INTERNET_PORT port = 0;
  bool secure = false;
};

bool ParseUrl(const std::wstring& url, ParsedUrl* parsed) {
  URL_COMPONENTS components{};
  components.dwStructSize = sizeof(components);
  components.dwHostNameLength = static_cast<DWORD>(-1);
  components.dwUrlPathLength = static_cast<DWORD>(-1);
  components.dwExtraInfoLength = static_cast<DWORD>(-1);
  if (!WinHttpCrackUrl(url.c_str(), 0, 0, &components)) {
    return false;
  }
  parsed->host.assign(components.lpszHostName, components.dwHostNameLength);
  parsed->path.assign(components.lpszUrlPath, components.dwUrlPathLength);
  if (components.dwExtraInfoLength > 0) {
    parsed->path.append(
        components.lpszExtraInfo, components.dwExtraInfoLength);
  }
  if (parsed->path.empty()) {
    parsed->path = L"/";
  }
  parsed->port = components.nPort;
  parsed->secure = components.nScheme == INTERNET_SCHEME_HTTPS;
  return !parsed->host.empty();
}

enum class DownloadStatus {
  kStarting,
  kRunning,
  kFinished,
  kPreempted,
  kFailed,
};

const char* DownloadStatusName(DownloadStatus status) {
  switch (status) {
    case DownloadStatus::kStarting:
      return "starting";
    case DownloadStatus::kRunning:
      return "running";
    case DownloadStatus::kFinished:
      return "finished";
    case DownloadStatus::kPreempted:
      return "preempted";
    case DownloadStatus::kFailed:
      return "failed";
  }
  return "failed";
}

struct DownloadSnapshot {
  int64_t id = 0;
  DownloadStatus status = DownloadStatus::kStarting;
  int64_t total_length = -1;
  uint64_t downloaded_bytes = 0;
  uint64_t persisted_bytes = 0;
  uint64_t received_bytes = 0;
  uint64_t primary_bytes = 0;
  uint64_t sample_bytes = 0;
  int64_t wave_done = 0;
  int64_t wave_bytes = 0;
  uint64_t peak_buffered_bytes = 0;
  int status_code = 0;
  uint64_t read_calls = 0;
  uint64_t write_calls = 0;
  bool response_received = false;
  DWORD win32_error = ERROR_SUCCESS;
  std::string etag;
  std::string failure_stage;
  std::string error;
};

class NativeDownload : public std::enable_shared_from_this<NativeDownload> {
 public:
  NativeDownload(
      HINTERNET session, int64_t id, std::wstring url,
      std::wstring local_path,
      std::unordered_map<std::string, std::string> headers,
      uint64_t initial_flush_bytes, std::string previous_tag)
      : session_(session),
        id_(id),
        url_(std::move(url)),
        local_path_(std::move(local_path)),
        headers_(std::move(headers)),
        initial_flush_bytes_(initial_flush_bytes),
        previous_tag_(std::move(previous_tag)) {}

  ~NativeDownload() { Join(); }

  void Start() {
    auto self = shared_from_this();
    thread_ = std::thread([self]() { self->Run(); });
  }

  void Cancel() {
    cancelled_.store(true, std::memory_order_release);
    HINTERNET request = nullptr;
    {
      std::lock_guard<std::mutex> lock(request_mutex_);
      request = request_;
      request_ = nullptr;
    }
    if (request != nullptr) {
      WinHttpCloseHandle(request);
    }
  }

  void Join() {
    if (thread_.joinable()) {
      thread_.join();
    }
  }

  // A caller lends at most three permits in addition to the existing GET.
  // Range children only own memory. This object remains the sole file writer.
  bool Boost(int64_t serial, int64_t lanes, int64_t gap, int64_t block) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state_.status != DownloadStatus::kRunning || state_.etag.empty() ||
        state_.total_length <= 0 || wave_ || serial <= state_.wave_done ||
        cancelled_ || lanes < 1 || lanes > 3 ||
        gap < kMiB / 2 || gap > 3 * kMiB ||
        block < kMiB / 4 || block > 2 * kMiB) return false;
    const uint64_t total = static_cast<uint64_t>(state_.total_length);
    const uint64_t first = state_.downloaded_bytes + static_cast<uint64_t>(gap);
    if (first >= total) return false;
    const uint64_t length = static_cast<uint64_t>(block);
    wave_ = std::make_unique<Wave>();
    wave_->serial = serial;
    try {
      for (int64_t i = 0; i < lanes; ++i) {
        const auto start = first + length * i;
        if (start >= total) break;
        auto lane = std::make_shared<NativeDownload>(
            session_, id_, url_, L"", headers_, 0, state_.etag);
        lane->range_ = std::make_unique<Block>();
        lane->range_->start = start;
        lane->range_->end = (std::min)(start + length, total);
        lane->range_->total = total;
        wave_->lanes.push_back(lane);
        lane->Start();
      }
    } catch (...) {
      wave_->Cancel();
    }
    return true;
  }

  void Revoke() {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (wave_) wave_->Cancel();
  }

  DownloadSnapshot Snapshot() {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (wave_ && wave_->Stopped()) {
      // The primary might be blocked on the server. Retire cancelled helpers
      // independently so that urgent requests can reclaim their permits.
      CompleteWave(*wave_, 0);
      wave_.reset();
    }
    auto copy = state_;
    copy.sample_bytes = copy.downloaded_bytes;
    if (wave_) {
      for (auto& lane : wave_->lanes) {
        copy.sample_bytes += lane->range_->received.load();
      }
    }
    // Don't free a permit (or join on the platform thread) before cleanup.
    if (copy.status != DownloadStatus::kRunning &&
        WaitForSingleObject(thread_.native_handle(), 0) != WAIT_OBJECT_0) {
      copy.status = DownloadStatus::kStarting;
    }
    return copy;
  }

 private:
  static constexpr int64_t kMiB = 1024 * 1024;
  struct Block {
    uint64_t start{}, end{}, total{};
    std::atomic<uint64_t> received{};
    std::atomic<bool> valid{};
    std::atomic<bool> rejected{};
    std::vector<uint8_t> data;
  };

  struct Wave {
    int64_t serial{};
    std::vector<std::shared_ptr<NativeDownload>> lanes;
    bool revoked{};
    void Cancel() {
      revoked = true;
      for (const auto& lane : lanes) lane->Cancel();
    }
    bool Stopped() {
      for (const auto& lane : lanes) {
        if (lane->thread_.joinable() &&
            WaitForSingleObject(lane->thread_.native_handle(), 0) != WAIT_OBJECT_0)
          return false;
      }
      return revoked || lanes.empty() || !lanes.front()->range_->valid.load();
    }
    void Join() {
      for (const auto& lane : lanes) lane->Join();
    }
  };

  void CompleteWave(const Wave& wave, uint64_t used) {
    state_.wave_done = wave.serial;
    state_.wave_bytes = static_cast<int64_t>(used);
    uint64_t held = 0;
    for (const auto& lane : wave.lanes) {
      // Matches rangeRejected in video_range_batch.dart. A late helper
      // remains retryable, unlike an incompatible range or validator.
      if (lane->range_->rejected.load()) state_.wave_bytes = -1;
      state_.received_bytes += lane->range_->received.load();
      held += lane->range_->data.size();
    }
    state_.peak_buffered_bytes = (std::max)(state_.peak_buffered_bytes, held);
  }

  void ReadBlock(HINTERNET request, DWORD status, const std::string& etag) {
    auto& block = *range_;
    if (status != HTTP_STATUS_PARTIAL_CONTENT || etag != previous_tag_ ||
        !IdentityEncoding(request) ||
        !MatchesRange(request, block.start, block.end, block.total)) {
      block.rejected.store(status < 500);
      return;
    }
    const auto length = static_cast<size_t>(block.end - block.start);
    block.data.resize(length);
    size_t offset = 0;
    while (offset < length && !cancelled_) {
      DWORD n = 0;
      if (!WinHttpReadData(request, block.data.data() + offset,
              static_cast<DWORD>(length - offset), &n) || !n) return;
      offset += n;
      block.received.store(offset);
    }
    BYTE extra{};
    DWORD n = 0;
    if (!cancelled_ && WinHttpReadData(request, &extra, 1, &n) && !n)
      block.valid.store(true);
  }

  void Fail(
      const std::string& message, const char* failure_stage,
      DWORD win32_error = ERROR_SUCCESS) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_.status = cancelled_.load(std::memory_order_acquire)
                        ? DownloadStatus::kPreempted
                        : DownloadStatus::kFailed;
    state_.failure_stage = failure_stage;
    state_.win32_error = win32_error;
    state_.error = message;
  }

  void SetStatus(DownloadStatus status) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_.status = status;
  }

  void CloseRequest(HINTERNET request) {
    bool owns_handle = false;
    {
      std::lock_guard<std::mutex> lock(request_mutex_);
      if (request_ == request) {
        request_ = nullptr;
        owns_handle = true;
      }
    }
    if (owns_handle) {
      WinHttpCloseHandle(request);
    }
  }

  void Run() {
    do {
      resume_ = false;
      RunOnce();
    } while (resume_ && !cancelled_);
    std::unique_ptr<Wave> pending;
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      if (cancelled_) state_.status = DownloadStatus::kPreempted;
      pending = std::move(wave_);
    }
    if (pending) {
      pending->Cancel();
      pending->Join();
      std::lock_guard<std::mutex> lock(state_mutex_);
      CompleteWave(*pending, 0);
    }
  }

  void RunOnce() {
    // Media transfer work must yield to Flutter presentation, Show and Cast.
    // This changes only this native worker thread's CPU scheduling priority;
    // it does not cap network throughput or alter the process/GPU policy.
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.id = id_;
      state_.status = DownloadStatus::kStarting;
    }
    const std::wstring part_path = local_path_ + L".part";
    if (!range_ && !EnsureParentDirectory(part_path)) {
      Fail("Unable to create the cache directory", "cache_directory");
      return;
    }
    uint64_t existing_bytes = range_ ? range_->start : 0;
    if (!range_ && !FileLength(part_path, &existing_bytes)) {
      Fail("Unable to inspect the partial file", "cache_inspect");
      return;
    }

    ParsedUrl parsed;
    if (!ParseUrl(url_, &parsed)) {
      Fail("Invalid HTTP URL", "url_parse");
      return;
    }
    HINTERNET connection = WinHttpConnect(
        session_, parsed.host.c_str(), parsed.port, 0);
    if (connection == nullptr) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpConnect", error), "connect_setup", error);
      return;
    }
    const DWORD flags = parsed.secure ? WINHTTP_FLAG_SECURE : 0;
    HINTERNET request = WinHttpOpenRequest(
        connection, L"GET", parsed.path.c_str(), nullptr,
        WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
    if (request == nullptr) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpOpenRequest", error), "request_setup", error);
      WinHttpCloseHandle(connection);
      return;
    }
    if (parsed.secure &&
        !WinHttpSetOption(
            request, WINHTTP_OPTION_CLIENT_CERT_CONTEXT,
            WINHTTP_NO_CLIENT_CERT_CONTEXT, 0)) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpSetOption(client certificate)", error),
           "client_cert_policy", error);
      WinHttpCloseHandle(request);
      WinHttpCloseHandle(connection);
      return;
    }
    {
      std::lock_guard<std::mutex> lock(request_mutex_);
      if (cancelled_.load(std::memory_order_acquire)) {
        WinHttpCloseHandle(request);
        WinHttpCloseHandle(connection);
        SetStatus(DownloadStatus::kPreempted);
        return;
      }
      request_ = request;
    }

    for (const auto& header : headers_) {
      const auto wide_name = Utf8ToWide(header.first);
      const auto wide_value = Utf8ToWide(header.second);
      if (wide_name.empty()) {
        continue;
      }
      const std::wstring line = wide_name + L": " + wide_value;
      WinHttpAddRequestHeaders(
          request, line.c_str(), static_cast<DWORD>(-1),
          WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    }
    WinHttpAddRequestHeaders(request, L"Accept-Encoding: identity", static_cast<DWORD>(-1),
        WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    if (existing_bytes > 0) {
      if (!previous_tag_.empty()) {
        const auto validator = L"If-Range: " + Utf8ToWide(previous_tag_);
        WinHttpAddRequestHeaders(request, validator.c_str(), static_cast<DWORD>(-1),
            WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
      }
      const std::wstring range =
          L"Range: bytes=" + std::to_wstring(existing_bytes) + L"-" +
          (range_ ? std::to_wstring(range_->end - 1) : L"");
      WinHttpAddRequestHeaders(
          request, range.c_str(), static_cast<DWORD>(-1),
          WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    }

    if (!WinHttpSendRequest(
            request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
            WINHTTP_NO_REQUEST_DATA, 0, 0, 0)) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpSendRequest", error), "send_request", error);
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    if (!WinHttpReceiveResponse(request, nullptr)) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpReceiveResponse", error), "receive_headers",
           error);
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.response_received = true;
    }
    DWORD status_code = 0;
    if (!QueryNumericHeader(request, WINHTTP_QUERY_STATUS_CODE, &status_code)) {
      const DWORD error = GetLastError();
      Fail(WinHttpError("WinHttpQueryHeaders", error), "query_status", error);
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.status_code = static_cast<int>(status_code);
    }
    constexpr DWORD kHttpStatusRangeNotSatisfiable = 416;
    const auto etag = StrongTag(request);
    if (range_) {
      ReadBlock(request, status_code, etag);
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    if (status_code == kHttpStatusRangeNotSatisfiable && existing_bytes > 0 &&
        !etag.empty() && etag == previous_tag_ &&
        QueryStringHeader(request, WINHTTP_QUERY_CONTENT_RANGE) ==
            L"bytes */" + std::to_wstring(existing_bytes)) {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.status = DownloadStatus::kFinished;
      state_.status_code = static_cast<int>(status_code);
      state_.total_length = static_cast<int64_t>(existing_bytes);
      state_.downloaded_bytes = existing_bytes;
      state_.persisted_bytes = existing_bytes;
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    if (status_code != HTTP_STATUS_OK &&
        status_code != HTTP_STATUS_PARTIAL_CONTENT) {
      Fail("Server returned HTTP " + std::to_string(status_code),
           "http_status");
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    const auto range_total = ExpectedLengthFromResponse(request, existing_bytes);
    const bool source_changed =
        (existing_bytes && !previous_tag_.empty() && previous_tag_ != etag) ||
        (continuation_total_ > 0 && status_code == HTTP_STATUS_OK);
    if (source_changed || (continuation_total_ > 0 && range_total != continuation_total_) ||
        !IdentityEncoding(request) ||
        (status_code == HTTP_STATUS_PARTIAL_CONTENT &&
         (range_total <= 0 || !MatchesRange(request, existing_bytes, range_total, range_total)))) {
      Fail("Unexpected media representation or byte range",
           source_changed ? "source_changed" : "response_range");
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    const bool append = status_code == HTTP_STATUS_PARTIAL_CONTENT &&
                        existing_bytes > 0;
    if (!append) {
      existing_bytes = 0;
    }
    const int64_t expected_length =
        ExpectedLengthFromResponse(request, existing_bytes);

    HANDLE file = CreateFileW(
        part_path.c_str(), GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
      Fail("Unable to open the partial file", "file_open", GetLastError());
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    LARGE_INTEGER position{};
    position.QuadPart = append ? static_cast<LONGLONG>(existing_bytes) : 0;
    if (!SetFilePointerEx(file, position, nullptr, FILE_BEGIN) ||
        (!append && !SetEndOfFile(file))) {
      Fail("Unable to position the partial file", "file_position",
           GetLastError());
      CloseHandle(file);
      CloseRequest(request);
      WinHttpCloseHandle(connection);
      return;
    }
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.status = DownloadStatus::kRunning;
      state_.status_code = static_cast<int>(status_code);
      state_.etag = etag;
      state_.total_length = expected_length;
      state_.downloaded_bytes = existing_bytes;
      state_.persisted_bytes = existing_bytes;
    }

    constexpr size_t kWriteBatchBytes = 1024 * 1024;
    std::vector<uint8_t> buffer(kWriteBatchBytes);
    size_t buffered_bytes = 0;
    auto buffered_since = std::chrono::steady_clock::time_point{};
    size_t write_threshold = static_cast<size_t>(initial_flush_bytes_);
    if (write_threshold == 0 || write_threshold > kWriteBatchBytes) {
      write_threshold = kWriteBatchBytes;
    }
    auto persist_buffer = [&]() {
      if (buffered_bytes == 0) {
        return true;
      }
      DWORD written = 0;
      if (!WriteFile(
              file, buffer.data(), static_cast<DWORD>(buffered_bytes),
              &written, nullptr) || written != buffered_bytes) {
        const DWORD error = GetLastError();
        Fail("WriteFile failed (Win32 " + std::to_string(error) + ")",
             "file_write", error);
        return false;
      }
      {
        std::lock_guard<std::mutex> lock(state_mutex_);
        state_.persisted_bytes += written;
        state_.write_calls++;
      }
      buffered_bytes = 0;
      buffered_since = std::chrono::steady_clock::time_point{};
      write_threshold = kWriteBatchBytes;
      return true;
    };
    bool io_ok = true;
    while (!cancelled_.load(std::memory_order_acquire)) {
      DWORD available_bytes = 0;
      if (!WinHttpQueryDataAvailable(request, &available_bytes)) {
        if (!cancelled_.load(std::memory_order_acquire)) {
          const DWORD error = GetLastError();
          Fail(WinHttpError("WinHttpQueryDataAvailable", error),
               "body_available", error);
        }
        io_ok = false;
        break;
      }
      if (available_bytes == 0) {
        if (!persist_buffer()) {
          io_ok = false;
        }
        break;
      }
      const size_t remaining_capacity = buffer.size() - buffered_bytes;
      const DWORD bytes_to_read =
          available_bytes < remaining_capacity
              ? available_bytes
              : static_cast<DWORD>(remaining_capacity);
      DWORD bytes_read = 0;
      if (!WinHttpReadData(
              request, buffer.data() + buffered_bytes,
              bytes_to_read, &bytes_read)) {
        if (!cancelled_.load(std::memory_order_acquire)) {
          const DWORD error = GetLastError();
          Fail(WinHttpError("WinHttpReadData", error), "body_read", error);
        }
        io_ok = false;
        break;
      }
      if (bytes_read == 0) {
        continue;
      }
      if (buffered_bytes == 0) {
        buffered_since = std::chrono::steady_clock::now();
      }
      std::unique_ptr<Wave> decision;
      size_t ready = 0;
      {
        std::lock_guard<std::mutex> lock(state_mutex_);
        size_t take = bytes_read;
        if (wave_ && !wave_->lanes.empty()) {
          const auto boundary = wave_->lanes.front()->range_->start;
          if (state_.downloaded_bytes + bytes_read >= boundary) {
            decision = std::move(wave_);
            if (!decision->revoked) {
              for (const auto& lane : decision->lanes) {
                if (!lane->range_->valid.load()) break;
                ++ready;
              }
            }
            if (ready) {
              // A single WinHttpReadData can span B. Only commit [offset,B).
              take = static_cast<size_t>(boundary - state_.downloaded_bytes);
              state_.status = DownloadStatus::kStarting;
            }
          }
        }
        buffered_bytes += take;
        state_.downloaded_bytes += take;
        state_.primary_bytes += bytes_read;
        state_.received_bytes += bytes_read;
        state_.read_calls++;
        if (buffered_bytes > state_.peak_buffered_bytes) {
          state_.peak_buffered_bytes = buffered_bytes;
        }
      }
      if (decision) {
        decision->Cancel();
        decision->Join();
        uint64_t used = 0;
        if (ready) {
          io_ok = persist_buffer();
          for (size_t i = 0; io_ok && i < ready && !cancelled_; ++i) {
            const auto& data = decision->lanes[i]->range_->data;
            DWORD written = 0;
            if (!WriteFile(file, data.data(), static_cast<DWORD>(data.size()),
                           &written, nullptr) || written != data.size()) {
              Fail("Failed to append verified video block", "file_write", GetLastError());
              io_ok = false;
              break;
            }
            used += written;
            std::lock_guard<std::mutex> lock(state_mutex_);
            state_.downloaded_bytes += written;
            state_.persisted_bytes += written;
            ++state_.write_calls;
          }
        }
        std::lock_guard<std::mutex> lock(state_mutex_);
        CompleteWave(*decision, used);
        if (ready) {
          previous_tag_ = etag;
          continuation_total_ = expected_length;
          resume_ = io_ok && state_.persisted_bytes < static_cast<uint64_t>(expected_length);
          break;
        }
      }
      // Keep large sequential writes on fast links, but do not leave a small
      // tail invisible to the progressive HTTP reader for seconds. This is a
      // normal WriteFile only; deliberately avoid FlushFileBuffers here.
      constexpr auto kMaxBufferedLatency = std::chrono::milliseconds(200);
      const bool latency_elapsed =
          buffered_since != std::chrono::steady_clock::time_point{} &&
          std::chrono::steady_clock::now() - buffered_since >=
              kMaxBufferedLatency;
      if ((buffered_bytes >= write_threshold || latency_elapsed) &&
          !persist_buffer()) {
        io_ok = false;
        break;
      }
    }
    CloseHandle(file);
    CloseRequest(request);
    WinHttpCloseHandle(connection);

    if (cancelled_.load(std::memory_order_acquire)) {
      SetStatus(DownloadStatus::kPreempted);
      return;
    }
    if (!io_ok || resume_) {
      return;
    }
    uint64_t actual_length = 0;
    if (!FileLength(part_path, &actual_length)) {
      Fail("Unable to inspect the completed partial file", "cache_inspect");
      return;
    }
    if (expected_length >= 0 &&
        actual_length != static_cast<uint64_t>(expected_length)) {
      Fail("Download ended early: " + std::to_string(actual_length) + "/" +
               std::to_string(expected_length) + " bytes",
           "body_length");
      return;
    }
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      state_.status = DownloadStatus::kFinished;
      state_.total_length = static_cast<int64_t>(actual_length);
      state_.downloaded_bytes = actual_length;
      state_.persisted_bytes = actual_length;
    }
  }

  HINTERNET session_ = nullptr;
  int64_t id_ = 0;
  std::wstring url_;
  std::wstring local_path_;
  std::unordered_map<std::string, std::string> headers_;
  uint64_t initial_flush_bytes_ = 1024 * 1024;
  std::string previous_tag_;
  std::unique_ptr<Block> range_;
  std::unique_ptr<Wave> wave_;
  bool resume_ = false;
  int64_t continuation_total_ = -1;
  std::atomic<bool> cancelled_{false};
  mutable std::mutex state_mutex_;
  DownloadSnapshot state_;
  std::mutex request_mutex_;
  HINTERNET request_ = nullptr;
  std::thread thread_;
};

class MediaIoRuntime {
 public:
  // PlaybackAssetCache counts primary, range and proxy requests together.
  // This map only tracks primary tasks and must allow the full pool.
  static constexpr size_t kMaxDownloads = 25;

  MediaIoRuntime() {
    session_ = WinHttpOpen(
        L"Kirakara/1.0", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
        WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (session_ != nullptr) {
      WinHttpSetTimeouts(session_, 10000, 10000, 10000, 10000);
    }
  }

  ~MediaIoRuntime() { Shutdown(); }

  bool available() const { return session_ != nullptr; }

  bool Start(
      int64_t id, const std::string& url, const std::string& local_path,
      std::unordered_map<std::string, std::string> headers,
      uint64_t initial_flush_bytes, const std::string& previous_tag) {
    if (session_ == nullptr || id <= 0) {
      return false;
    }
    const auto wide_url = Utf8ToWide(url);
    const auto wide_path = Utf8ToWide(local_path);
    if (wide_url.empty() || wide_path.empty()) {
      return false;
    }
    auto task = std::make_shared<NativeDownload>(
        session_, id, wide_url, wide_path, std::move(headers),
        initial_flush_bytes, previous_tag);
    {
      std::lock_guard<std::mutex> lock(tasks_mutex_);
      if (tasks_.size() >= kMaxDownloads || tasks_.find(id) != tasks_.end()) {
        return false;
      }
      tasks_.emplace(id, task);
    }
    task->Start();
    return true;
  }

  bool Boost(int64_t id, int64_t serial, int64_t lanes, int64_t gap, int64_t block) {
    const auto task = Find(id);
    return task && task->Boost(serial, lanes, gap, block);
  }
  void Revoke(int64_t id) {
    const auto task = Find(id);
    if (task) task->Revoke();
  }

  void Cancel(int64_t id) {
    const auto task = Find(id);
    if (task != nullptr) {
      task->Cancel();
    }
  }

  EncodableList Poll() const {
    std::vector<std::shared_ptr<NativeDownload>> tasks;
    {
      std::lock_guard<std::mutex> lock(tasks_mutex_);
      tasks.reserve(tasks_.size());
      for (const auto& entry : tasks_) {
        tasks.push_back(entry.second);
      }
    }
    EncodableList result;
    result.reserve(tasks.size());
    for (const auto& task : tasks) {
      const auto state = task->Snapshot();
      EncodableMap encoded;
      encoded.emplace(EncodableValue("id"), EncodableValue(state.id));
      encoded.emplace(
          EncodableValue("status"),
          EncodableValue(std::string(DownloadStatusName(state.status))));
      encoded.emplace(EncodableValue("waveDone"), EncodableValue(state.wave_done));
      encoded.emplace(EncodableValue("waveBytes"), EncodableValue(state.wave_bytes));
      encoded.emplace(EncodableValue("primary"), EncodableValue(static_cast<int64_t>(state.primary_bytes)));
      encoded.emplace(EncodableValue("sample"), EncodableValue(static_cast<int64_t>(state.sample_bytes)));
      if (!state.etag.empty()) {
        encoded.emplace(EncodableValue("etag"), EncodableValue(state.etag));
      }
      if (state.total_length >= 0) {
        encoded.emplace(
            EncodableValue("totalLength"),
            EncodableValue(state.total_length));
      }
      encoded.emplace(
          EncodableValue("downloadedBytes"),
          EncodableValue(static_cast<int64_t>(state.downloaded_bytes)));
      encoded.emplace(
          EncodableValue("persistedBytes"),
          EncodableValue(static_cast<int64_t>(state.persisted_bytes)));
      encoded.emplace(
          EncodableValue("receivedBytes"),
          EncodableValue(static_cast<int64_t>(state.received_bytes)));
      encoded.emplace(
          EncodableValue("statusCode"),
          EncodableValue(static_cast<int64_t>(state.status_code)));
      encoded.emplace(
          EncodableValue("responseReceived"),
          EncodableValue(state.response_received));
      if (state.win32_error != ERROR_SUCCESS) {
        encoded.emplace(
            EncodableValue("win32Error"),
            EncodableValue(static_cast<int64_t>(state.win32_error)));
      }
      if (!state.failure_stage.empty()) {
        encoded.emplace(
            EncodableValue("failureStage"),
            EncodableValue(state.failure_stage));
      }
      encoded.emplace(
          EncodableValue("readCalls"),
          EncodableValue(static_cast<int64_t>(state.read_calls)));
      encoded.emplace(
          EncodableValue("writeCalls"),
          EncodableValue(static_cast<int64_t>(state.write_calls)));
      encoded.emplace(
          EncodableValue("peakBufferedBytes"),
          EncodableValue(static_cast<int64_t>(state.peak_buffered_bytes)));
      if (!state.error.empty()) {
        encoded.emplace(
            EncodableValue("error"), EncodableValue(state.error));
      }
      result.emplace_back(encoded);
    }
    return result;
  }

  void Release(int64_t id) {
    std::shared_ptr<NativeDownload> task;
    {
      std::lock_guard<std::mutex> lock(tasks_mutex_);
      const auto found = tasks_.find(id);
      if (found == tasks_.end()) {
        return;
      }
      task = found->second;
      tasks_.erase(found);
    }
    task->Join();
  }

  void Shutdown() {
    std::vector<std::shared_ptr<NativeDownload>> tasks;
    {
      std::lock_guard<std::mutex> lock(tasks_mutex_);
      for (const auto& entry : tasks_) {
        tasks.push_back(entry.second);
      }
      tasks_.clear();
    }
    for (const auto& task : tasks) {
      task->Cancel();
    }
    for (const auto& task : tasks) {
      task->Join();
    }
    if (session_ != nullptr) {
      WinHttpCloseHandle(session_);
      session_ = nullptr;
    }
  }

 private:
  std::shared_ptr<NativeDownload> Find(int64_t id) const {
    std::lock_guard<std::mutex> lock(tasks_mutex_);
    const auto found = tasks_.find(id);
    return found == tasks_.end() ? nullptr : found->second;
  }

  HINTERNET session_ = nullptr;
  mutable std::mutex tasks_mutex_;
  std::unordered_map<int64_t, std::shared_ptr<NativeDownload>> tasks_;
};

std::unique_ptr<flutter::MethodChannel<EncodableValue>> g_media_io_channel;
std::unique_ptr<MediaIoRuntime> g_media_io_runtime;

void HandleMethodCall(
    const MethodCall& call, std::unique_ptr<MethodResult> result) {
  const auto* arguments =
      call.arguments() == nullptr
          ? nullptr
          : std::get_if<EncodableMap>(call.arguments());
  if (call.method_name() == "probe") {
    EncodableMap value;
    value.emplace(EncodableValue("version"), EncodableValue(int32_t{1}));
    value.emplace(
        EncodableValue("backend"), EncodableValue("winhttp"));
    value.emplace(
        EncodableValue("available"),
        EncodableValue(g_media_io_runtime != nullptr &&
                       g_media_io_runtime->available()));
    result->Success(value);
    return;
  }
  if (g_media_io_runtime == nullptr || !g_media_io_runtime->available()) {
    result->Error("unavailable", "WinHTTP media backend is unavailable");
    return;
  }
  if (call.method_name() == "start") {
    const auto id = IntValue(arguments, "id");
    const auto initial_flush_bytes =
        IntValue(arguments, "initialFlushBytes", 1024 * 1024);
    const bool started = g_media_io_runtime->Start(
        id, StringValue(arguments, "url"),
        StringValue(arguments, "localPath"),
        StringMapValue(arguments, "headers"),
        initial_flush_bytes > 0
            ? static_cast<uint64_t>(initial_flush_bytes)
            : static_cast<uint64_t>(1024 * 1024),
        StringValue(arguments, "previousTag"));
    if (!started) {
      result->Error("start_failed", "Unable to start native download");
    } else {
      result->Success(EncodableValue(true));
    }
    return;
  }
  if (call.method_name() == "boost") {
    result->Success(EncodableValue(g_media_io_runtime->Boost(
        IntValue(arguments, "id"), IntValue(arguments, "serial"),
        IntValue(arguments, "lanes"), IntValue(arguments, "gap"),
        IntValue(arguments, "length"))));
    return;
  }
  if (call.method_name() == "revoke") {
    g_media_io_runtime->Revoke(IntValue(arguments, "id"));
    result->Success();
    return;
  }
  if (call.method_name() == "cancel") {
    g_media_io_runtime->Cancel(IntValue(arguments, "id"));
    result->Success();
    return;
  }
  if (call.method_name() == "poll") {
    result->Success(g_media_io_runtime->Poll());
    return;
  }
  if (call.method_name() == "release") {
    g_media_io_runtime->Release(IntValue(arguments, "id"));
    result->Success();
    return;
  }
  if (call.method_name() == "shutdown") {
    g_media_io_runtime->Shutdown();
    result->Success();
    return;
  }
  result->NotImplemented();
}

}  // namespace

void RegisterMediaIoBridge(flutter::BinaryMessenger* messenger) {
  g_media_io_runtime = std::make_unique<MediaIoRuntime>();
  g_media_io_channel =
      std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "kirakara/media_io",
          &flutter::StandardMethodCodec::GetInstance());
  g_media_io_channel->SetMethodCallHandler(HandleMethodCall);
}

void ShutdownMediaIoBridge() {
  g_media_io_channel.reset();
  g_media_io_runtime.reset();
}
