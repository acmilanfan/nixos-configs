// Root helper used by the XREAL wake daemon on mac-home.
// Connects to Karabiner-VirtualHIDDevice-Daemon, initializes the virtual
// keyboard if needed, and taps F19 (down/up). The synthetic HID activity
// finishes waking the display path when arriving from the USB-C dark wake.
#include <atomic>
#include <chrono>
#include <csignal>
#include <filesystem>
#include <functional>
#include <iostream>
#include <memory>
#include <optional>
#include <pqrs/dispatcher.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_driver.hpp>
#include <pqrs/karabiner/driverkit/virtual_hid_device_service.hpp>
#include <pqrs/local_datagram.hpp>
#include <thread>

int
main(void) {
  std::atomic<bool> ready(false);
  std::atomic<bool> failed(false);

  pqrs::dispatcher::extra::initialize_shared_dispatcher();

  auto client = std::make_unique<pqrs::karabiner::driverkit::virtual_hid_device_service::client>();

  client->warning_reported.connect([](auto&& message) {
    std::cerr << "hid-tickle: warning: " << message << std::endl;
  });
  client->connected.connect([&client] {
    std::cerr << "hid-tickle: connected" << std::endl;
    pqrs::karabiner::driverkit::virtual_hid_device_service::virtual_hid_keyboard_parameters parameters;
    parameters.set_country_code(pqrs::hid::country_code::us);
    client->async_virtual_hid_keyboard_initialize(parameters);
  });
  client->connect_failed.connect([&failed](auto&& error_code) {
    std::cerr << "hid-tickle: connect_failed " << error_code << std::endl;
    failed = true;
  });
  client->closed.connect([&failed] {
    std::cerr << "hid-tickle: closed" << std::endl;
    failed = true;
  });
  client->error_occurred.connect([](auto&& error_code) {
    std::cerr << "hid-tickle: error_occurred " << error_code << std::endl;
  });
  client->driver_activated.connect([](auto&& driver_activated) {
    std::cerr << "hid-tickle: driver_activated " << driver_activated << std::endl;
  });
  client->driver_connected.connect([](auto&& driver_connected) {
    std::cerr << "hid-tickle: driver_connected " << driver_connected << std::endl;
  });
  client->driver_version_mismatched.connect([](auto&& mismatched) {
    std::cerr << "hid-tickle: driver_version_mismatched " << mismatched << std::endl;
  });
  client->virtual_hid_keyboard_ready.connect([&ready](auto&& is_ready) {
    std::cerr << "hid-tickle: keyboard_ready " << is_ready << std::endl;
    if (is_ready) {
      ready = true;
    }
  });

  client->async_start();

  for (int i = 0; i < 100 && !ready && !failed; i++) {
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
  }
  if (!ready || failed) {
    std::cerr << "hid-tickle: virtual keyboard not ready" << std::endl;
    client->async_stop();
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    pqrs::dispatcher::extra::terminate_shared_dispatcher();
    return 1;
  }

  // Small pause so the daemon finishes its initialization handshake.
  std::this_thread::sleep_for(std::chrono::milliseconds(200));

  {
    pqrs::karabiner::driverkit::virtual_hid_device_driver::hid_report::keyboard_input report;
    report.keys.insert(type_safe::get(pqrs::hid::usage::keyboard_or_keypad::keyboard_f19));
    client->async_post_report(report);
  }
  std::this_thread::sleep_for(std::chrono::milliseconds(40));
  {
    pqrs::karabiner::driverkit::virtual_hid_device_driver::hid_report::keyboard_input report;
    client->async_post_report(report);
  }
  std::this_thread::sleep_for(std::chrono::milliseconds(300));

  client->async_stop();
  std::this_thread::sleep_for(std::chrono::milliseconds(200));
  pqrs::dispatcher::extra::terminate_shared_dispatcher();
  std::cerr << "hid-tickle: sent F19" << std::endl;
  return 0;
}
