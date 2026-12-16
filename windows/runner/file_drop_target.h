#ifndef RUNNER_FILE_DROP_TARGET_H_
#define RUNNER_FILE_DROP_TARGET_H_

#include <ole2.h>
#include <windows.h>

#include <atomic>
#include <functional>
#include <string>
#include <vector>

namespace flspeak {

struct FileDropPayload {
  std::string type;
  double x = 0.0;
  double y = 0.0;
  std::vector<std::string> paths;
};

// COM IDropTarget implementation for native Windows file drag-and-drop.
// Delivers enter/update/leave/drop lifecycle events with top-left logical pixel
// coordinates and filters non-file drags via CF_HDROP.
class FileDropTarget final : public IDropTarget {
 public:
  using Callback = std::function<void(const FileDropPayload&)>;

  FileDropTarget(HWND hwnd, Callback callback);
  ~FileDropTarget();

  FileDropTarget(const FileDropTarget&) = delete;
  FileDropTarget& operator=(const FileDropTarget&) = delete;

  // IUnknown:
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** ppv_object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IDropTarget:
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data_object,
                                      DWORD key_state,
                                      POINTL pt,
                                      DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragOver(DWORD key_state,
                                     POINTL pt,
                                     DWORD* effect) override;
  HRESULT STDMETHODCALLTYPE DragLeave() override;
  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data_object,
                                 DWORD key_state,
                                 POINTL pt,
                                 DWORD* effect) override;

 private:
  bool HasFileDrop(IDataObject* data_object) const;
  void ScreenToLogical(POINTL pt, double* out_x, double* out_y) const;
  std::vector<std::string> ExtractPaths(IDataObject* data_object) const;

  std::atomic<ULONG> ref_count_{1};
  HWND hwnd_ = nullptr;
  Callback callback_;
  bool drag_has_files_ = false;
};

}  // namespace flspeak

#endif  // RUNNER_FILE_DROP_TARGET_H_
