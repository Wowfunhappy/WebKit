/*
 * Copyright (C) 2014 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#include <wtf/Platform.h>
#if ENABLE(GAMEPAD) && PLATFORM(MAC)

#include <IOKit/hid/IOHIDManager.h>
#include <IOKit/IOKitLib.h> // AQUAWEBKIT: IONotificationPortRef, for m_deviceInterestNotificationPort.
#include <WebCore/GamepadProvider.h>
#include <WebCore/HIDGamepad.h>
#include <WebCore/Timer.h>
#include <pal/spi/cocoa/IOKitSPI.h>
#include <wtf/Deque.h>
#include <wtf/HashMap.h>
#include <wtf/RetainPtr.h>
#include <wtf/WorkQueue.h>

namespace WebCore {

class GamepadProviderClient;

class HIDGamepadProvider final : public GamepadProvider, public CanMakeCheckedPtr<HIDGamepadProvider> {
    WTF_MAKE_NONCOPYABLE(HIDGamepadProvider);
    WTF_MAKE_TZONE_ALLOCATED(HIDGamepadProvider);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(HIDGamepadProvider);
    friend class NeverDestroyed<HIDGamepadProvider>;
public:
    WEBCORE_EXPORT static HIDGamepadProvider& singleton();

    // Do nothing since this is a singleton.
    void ref() const { }
    void deref() const { }

    WEBCORE_EXPORT void startMonitoringGamepads(GamepadProviderClient&) final;
    WEBCORE_EXPORT void stopMonitoringGamepads(GamepadProviderClient&) final;
    const Vector<WeakPtr<PlatformGamepad>>& platformGamepads() LIFETIME_BOUND final { return m_gamepadVector; }
    void playEffect(unsigned, const String&, GamepadHapticEffectType, const GamepadEffectParameters&, CompletionHandler<void(bool)>&&) final;
    void stopEffects(unsigned, const String&, CompletionHandler<void()>&&) final;

    WEBCORE_EXPORT void stopMonitoringInput();
    WEBCORE_EXPORT void startMonitoringInput();

    void deviceAdded(IOHIDDeviceRef);
    void deviceRemoved(IOHIDDeviceRef);
    void valuesChanged(IOHIDValueRef);
    void deviceInterestMessage(uintptr_t token, natural_t messageType, uintptr_t messageArgument); // AQUAWEBKIT: see m_seizedDevices.

    void ignoreGameControllerFrameworkDevices() { m_ignoresGameControllerFrameworkDevices = true; }

    size_t numberOfConnectedGamepads() const { return m_gamepadMap.size(); };

private:
    HIDGamepadProvider();

    std::unique_ptr<HIDGamepad> removeGamepadForDevice(IOHIDDeviceRef);

    void openAndScheduleManager();
    void closeAndUnscheduleManager();
    void createManager(); // AQUAWEBKIT: see HIDGamepadProvider::createManager().

    void NODELETE initialGamepadsConnectedTimerFired();
    void inputNotificationTimerFired();

    unsigned NODELETE indexForNewlyConnectedDevice();

    Vector<WeakPtr<PlatformGamepad>> m_gamepadVector;
    HashMap<IOHIDDeviceRef, std::unique_ptr<HIDGamepad>> m_gamepadMap;

    // const RetainPtr<IOHIDManagerRef> m_manager;
    RetainPtr<IOHIDManagerRef> m_manager; // AQUAWEBKIT: one per monitoring session; see HIDGamepadProvider::createManager().
    bool m_monitorsInput { false }; // AQUAWEBKIT: the input-value callback state createManager() gives a new manager.

    bool m_initialGamepadsConnected { false };
    bool m_ignoresGameControllerFrameworkDevices { false };

    Timer m_initialGamepadsConnectedTimer;
    Timer m_inputNotificationTimer;

#if HAVE(MULTIGAMEPADPROVIDER_SUPPORT)
    HashSet<RetainPtr<IOHIDDeviceRef>> m_gameControllerManagedGamepads;
#endif // HAVE(MULTIGAMEPADPROVIDER_SUPPORT)

    // AQUAWEBKIT: a device another process has seized delivers no input; it is kept out of
    // m_gamepadMap until the device's general-interest notification reports the seize released.
    // Each notification's refcon is a token unique to that registration.
    struct DeviceInterestNotification {
        uintptr_t token { 0 };
        io_object_t notification { IO_OBJECT_NULL };
    };
    void registerDeviceInterestNotification(IOHIDDeviceRef);
    void unregisterDeviceInterestNotification(IOHIDDeviceRef);
    IONotificationPortRef m_deviceInterestNotificationPort { nullptr };
    HashMap<RetainPtr<IOHIDDeviceRef>, DeviceInterestNotification> m_deviceInterestNotifications;
    uintptr_t m_lastDeviceInterestToken { 0 };
    HashSet<RetainPtr<IOHIDDeviceRef>> m_seizedDevices;
};

} // namespace WebCore

#endif // ENABLE(GAMEPAD) && PLATFORM(MAC)
