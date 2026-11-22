/*
 * Copyright (C) 2026 Wowfunhappy. All rights reserved.
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A PushServiceConnection backed by the Mozilla autopush
// service (push.services.mozilla.com) instead of the Apple Push Service. 10.9's apsd
// cannot mint web-push URL tokens (no -[APSConnection requestURLTokenForInfo:completion:]),
// so this port speaks the same WebSocket protocol Firefox uses: `hello` establishes a
// persistent user-agent id (uaid), `register` creates one channel per subscription and
// returns the public push endpoint, and `notification` messages deliver RFC 8291
// ciphertext which is handed to PushService in the exact userInfo shape apsd would use.
//
// The uaid is surfaced through the existing public-token plumbing: PushService persists
// it as the "public token" and clears every subscription when it changes, which matches
// autopush semantics (a new uaid means the server dropped all channels).
//
// The channelID -> topic map and the uaid live in MozillaPushService.plist alongside
// PushDatabase.db; autopush needs the full channel list at every `hello`, and an
// incoming notification only carries the channelID, which must map back to a topic.

#pragma once

#if USE(MOZILLA_PUSH_SERVICE)

#include "MozillaPushWebSocket.h"
#include "PushServiceConnection.h"
#include <wtf/Deque.h>
#include <wtf/HashMap.h>
#include <wtf/MonotonicTime.h>
#include <wtf/OSObjectPtr.h>
#include <wtf/RetainPtr.h>
#include <wtf/RunLoop.h>
#include <wtf/Seconds.h>
#include <wtf/spi/darwin/XPCSPI.h>

OBJC_CLASS MozillaPushServiceConnectionSocketDelegate;

namespace WebPushD {

class MozillaPushServiceConnection final : public PushServiceConnection {
public:
    // storageDirectory holds MozillaPushService.plist; pass the PushDatabase directory.
    static Ref<MozillaPushServiceConnection> create(const String& storageDirectory);
    ~MozillaPushServiceConnection();

    void subscribe(const String& topic, const Vector<uint8_t>& vapidPublicKey, SubscribeHandler&&) override;
    void unsubscribe(const String& topic, const Vector<uint8_t>& vapidPublicKey, UnsubscribeHandler&&) override;

    Vector<String> enabledTopics() override { return m_enabledTopics; }
    Vector<String> ignoredTopics() override { return m_ignoredTopics; }
    Vector<String> opportunisticTopics() override { return m_opportunisticTopics; }
    Vector<String> nonWakingTopics() override { return m_nonWakingTopics; }

    void setEnabledTopics(Vector<String>&&) override;
    void setIgnoredTopics(Vector<String>&& topics) override { m_ignoredTopics = WTF::move(topics); }
    void setOpportunisticTopics(Vector<String>&& topics) override { m_opportunisticTopics = WTF::move(topics); }
    void setNonWakingTopics(Vector<String>&& topics) override { m_nonWakingTopics = WTF::move(topics); }
    void setTopicLists(TopicLists&&) override;

    void acknowledgePushMessage(PushMessageReceipt, PushMessageDisposition) override;

    // Called by the socket delegate; main run loop only.
    void socketDidOpen();
    void socketDidReceiveMessage(NSString *);
    void socketDidClose(NSError *);
    void socketDidObserveActivity();

private:
    explicit MozillaPushServiceConnection(const String& storageDirectory);

    enum class State : uint8_t { Disconnected, Connecting, Connected };

    struct PendingSubscribe {
        String topic;
        Vector<uint8_t> vapidPublicKey;
        SubscribeHandler handler;
    };
    struct PendingUnsubscribe {
        String topic;
        UnsubscribeHandler handler;
    };
    struct InflightRegister {
        String topic;
        SubscribeHandler handler;
        std::unique_ptr<RunLoop::Timer> timeoutTimer;
    };
    struct InflightUnregister {
        String topic;
        UnsubscribeHandler handler;
        std::unique_ptr<RunLoop::Timer> timeoutTimer;
    };

    void connectIfNeeded();
    void disconnectSocket();
    void disconnectIfNoLongerNeeded();
    void scheduleReconnect();
    bool hasSubscriptionsOrPendingRequests() const;
    void updateProcessLifecycleAssertion();
    void connectionAttemptTimedOut();
    void keepAliveTimerFired();

    void sendJSONMessage(NSDictionary *);
    void sendHello();
    void flushPendingRequests();

    void handleHelloReply(NSDictionary *);
    void handleRegisterReply(NSDictionary *);
    void handleUnregisterReply(NSDictionary *);
    void handleNotification(NSDictionary *);
    void sendAckForChannel(NSString *channelID, id version, PushMessageDisposition);

    void failInflightAndPendingRequests(NSError *);

    void loadPersistentState();
    void savePersistentState();
    String persistentStatePath() const;

    String m_serverURLString;
    String m_storageDirectory;

    State m_state { State::Disconnected };
    RetainPtr<MozillaPushWebSocket> m_socket;
    RetainPtr<MozillaPushServiceConnectionSocketDelegate> m_socketDelegate;

    // This connection is the daemon's push transport, so launchd must leave the process alone for
    // as long as the transport is held: the transaction is taken while the socket is up or coming
    // back up, and dropped when the connection has nothing left to hold.
    OSObjectPtr<os_transaction_t> m_processLifecycleAssertion;

    String m_uaid;
    HashMap<String, String> m_channelToTopic;

    // Messages handed to the daemon, keyed by the receipt that acknowledges them. The server
    // replays everything it has not seen acknowledged after each hello, under the same
    // channel and version, and never confirms an acknowledgement. A delivery therefore
    // outlives both its socket and its acknowledgement: a replay puts it back on the wire
    // and repeats the acknowledgement it already has, and only a delivery with none reaches
    // the daemon. Acknowledged deliveries are remembered for as long as their channel is,
    // up to the reference client's dom.push.maxRecentMessageIDsPerSubscription each.
    struct Delivery {
        String channelID;
        RetainPtr<id> version;
        bool isOnCurrentSocket { true };
        std::optional<PushMessageDisposition> disposition;
        uint64_t acknowledgementOrder { 0 };
    };
    static constexpr unsigned maxAcknowledgedDeliveriesPerChannel = 100;
    void forgetOldestAcknowledgedDeliveries(const String& channelID);
    void forgetAcknowledgedDeliveries(const String& channelID);
    HashMap<PushMessageReceipt, Delivery> m_deliveries;
    uint64_t m_lastAcknowledgementOrder { 0 };
    PushMessageReceipt m_lastPushMessageReceipt { noPushMessageReceipt };

    Deque<PendingSubscribe> m_pendingSubscribes;
    Deque<PendingUnsubscribe> m_pendingUnsubscribes;
    HashMap<String, InflightRegister> m_inflightRegisters;
    HashMap<String, InflightUnregister> m_inflightUnregisters;

    unsigned m_consecutiveConnectionFailures { 0 };
    RunLoop::Timer m_reconnectTimer;
    RunLoop::Timer m_connectionAttemptTimer;
    RunLoop::Timer m_keepAliveTimer;
    MonotonicTime m_lastActivityTime;
    bool m_sentKeepAlivePing { false };

    Vector<String> m_enabledTopics;
    Vector<String> m_ignoredTopics;
    Vector<String> m_opportunisticTopics;
    Vector<String> m_nonWakingTopics;
};

} // namespace WebPushD

#endif // USE(MOZILLA_PUSH_SERVICE)
