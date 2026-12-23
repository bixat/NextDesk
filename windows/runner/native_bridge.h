#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <queue>
#include <thread>

// Native Windows services for NextDesk on the `nextdesk/native` channel, the
// counterpart of macos/Runner/MainFlutterWindow.swift: screen info and
// capture, the UI Automation tree, background actions, the stop hotkey, user
// idle time and the agent cursor.
class NativeBridge {
 public:
  NativeBridge(flutter::BinaryMessenger* messenger, HWND window);
  ~NativeBridge();

  // Called from the top-level window procedure. Returns true when the
  // message was NextDesk's own and is handled.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  using Result = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              Result result);
  // Runs [work] on the UI Automation thread; its answer is delivered on the
  // platform thread.
  void RunOnAutomationThread(std::function<void()> work);
  void PostToPlatform(std::function<void()> work);
  void AutomationLoop();

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_;

  std::thread automation_thread_;
  std::mutex mutex_;
  std::condition_variable wake_;
  std::queue<std::function<void()>> tasks_;
  bool stopping_ = false;
};

#endif  // RUNNER_NATIVE_BRIDGE_H_
