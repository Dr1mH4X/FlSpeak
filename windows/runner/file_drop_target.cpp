#include "file_drop_target.h"

#include <shellapi.h>

#include <utility>

namespace flspeak {

namespace {

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return {};
  }
  const int required = ::WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0,
      nullptr, nullptr);
  if (required <= 0) {
    return {};
  }
  std::string out(static_cast<size_t>(required), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                        out.data(), required, nullptr, nullptr);
  return out;
}

double ScaleFactorForWindow(HWND hwnd) {
  const UINT dpi = hwnd != nullptr ? ::GetDpiForWindow(hwnd) : 96;
  return dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
}

}  // namespace

FileDropTarget::FileDropTarget(HWND hwnd, Callback callback)
    : hwnd_(hwnd), callback_(std::move(callback)) {}

FileDropTarget::~FileDropTarget() = default;

HRESULT STDMETHODCALLTYPE FileDropTarget::QueryInterface(REFIID riid,
                                                         void** ppv_object) {
  if (ppv_object == nullptr) {
    return E_POINTER;
  }
  if (riid == IID_IUnknown || riid == IID_IDropTarget) {
    *ppv_object = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }
  *ppv_object = nullptr;
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE FileDropTarget::AddRef() {
  return ++ref_count_;
}

ULONG STDMETHODCALLTYPE FileDropTarget::Release() {
  const ULONG remaining = --ref_count_;
  if (remaining == 0) {
    delete this;
  }
  return remaining;
}

bool FileDropTarget::HasFileDrop(IDataObject* data_object) const {
  if (data_object == nullptr) {
    return false;
  }
  FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  return data_object->QueryGetData(&format) == S_OK;
}

void FileDropTarget::ScreenToLogical(POINTL pt,
                                     double* out_x,
                                     double* out_y) const {
  POINT client_pt = {pt.x, pt.y};
  if (hwnd_ != nullptr) {
    ::ScreenToClient(hwnd_, &client_pt);
  }
  const double scale = ScaleFactorForWindow(hwnd_);
  *out_x = static_cast<double>(client_pt.x) / scale;
  *out_y = static_cast<double>(client_pt.y) / scale;
}

std::vector<std::string> FileDropTarget::ExtractPaths(
    IDataObject* data_object) const {
  std::vector<std::string> paths;
  if (data_object == nullptr) {
    return paths;
  }
  FORMATETC format = {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium{};
  if (FAILED(data_object->GetData(&format, &medium))) {
    return paths;
  }
  if (medium.tymed == TYMED_HGLOBAL && medium.hGlobal != nullptr) {
    HDROP hdrop = static_cast<HDROP>(::GlobalLock(medium.hGlobal));
    if (hdrop != nullptr) {
      const UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
      paths.reserve(count);
      for (UINT i = 0; i < count; ++i) {
        const UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
        if (len == 0) {
          continue;
        }
        std::wstring buffer(static_cast<size_t>(len) + 1, L'\0');
        const UINT copied =
            ::DragQueryFileW(hdrop, i, buffer.data(), len + 1);
        if (copied > 0) {
          buffer.resize(copied);
          std::string utf8 = WideToUtf8(buffer);
          if (!utf8.empty()) {
            paths.push_back(std::move(utf8));
          }
        }
      }
      ::GlobalUnlock(medium.hGlobal);
    }
  }
  ::ReleaseStgMedium(&medium);
  return paths;
}

HRESULT STDMETHODCALLTYPE FileDropTarget::DragEnter(IDataObject* data_object,
                                                    DWORD /*key_state*/,
                                                    POINTL pt,
                                                    DWORD* effect) {
  drag_has_files_ = HasFileDrop(data_object);
  if (!drag_has_files_) {
    if (effect != nullptr) {
      *effect = DROPEFFECT_NONE;
    }
    return S_OK;
  }
  FileDropPayload payload;
  payload.type = "enter";
  ScreenToLogical(pt, &payload.x, &payload.y);
  if (callback_) {
    callback_(payload);
  }
  if (effect != nullptr) {
    *effect = DROPEFFECT_COPY;
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE FileDropTarget::DragOver(DWORD /*key_state*/,
                                                   POINTL pt,
                                                   DWORD* effect) {
  if (!drag_has_files_) {
    if (effect != nullptr) {
      *effect = DROPEFFECT_NONE;
    }
    return S_OK;
  }
  FileDropPayload payload;
  payload.type = "update";
  ScreenToLogical(pt, &payload.x, &payload.y);
  if (callback_) {
    callback_(payload);
  }
  if (effect != nullptr) {
    *effect = DROPEFFECT_COPY;
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE FileDropTarget::DragLeave() {
  if (drag_has_files_) {
    drag_has_files_ = false;
    if (callback_) {
      FileDropPayload payload;
      payload.type = "leave";
      callback_(payload);
    }
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE FileDropTarget::Drop(IDataObject* data_object,
                                               DWORD /*key_state*/,
                                               POINTL pt,
                                               DWORD* effect) {
  const bool had_files = drag_has_files_ || HasFileDrop(data_object);
  drag_has_files_ = false;
  if (!had_files) {
    if (effect != nullptr) {
      *effect = DROPEFFECT_NONE;
    }
    return S_OK;
  }
  FileDropPayload payload;
  payload.type = "drop";
  ScreenToLogical(pt, &payload.x, &payload.y);
  payload.paths = ExtractPaths(data_object);
  if (payload.paths.empty()) {
    if (effect != nullptr) {
      *effect = DROPEFFECT_NONE;
    }
    return S_OK;
  }
  if (callback_) {
    callback_(payload);
  }
  if (effect != nullptr) {
    *effect = DROPEFFECT_COPY;
  }
  return S_OK;
}

}  // namespace flspeak
