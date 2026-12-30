# Happy Docs

This folder documents how Happy works internally, with a focus on protocol, backend architecture, deployment, and the CLI tool. Start here.

Mobile clients are native [iOS](../packages/happy-ios) and
[Android](../packages/happy-android), with shared
[JSON translations](../packages/happy-i18n). The React Native/Expo
app and expo-tailcat have been removed. Older plans and porting notes that
mention their paths describe historical implementations available in Git.

## Index

### Build or operate this checkout

- [Development setup](CONTRIBUTING.md#development-setup) and [development environments](dev-environments.md) cover workspace builds, test projects and daemon settings.
- The [CLI guide](../packages/happy-cli/README.md) covers the fork's personal sessions. See [CLI architecture](cli-architecture.md) for the daemon and server boundary.
- Choose a [server deployment](deployment.md#choose-a-runtime), including the [personal macOS relay](../packages/happy-server-self-host/README.md#personal-macos-relay). Read [backend architecture](backend-architecture.md) and [multi-process operation](multi-process.md) before adding replicas.

### Trace a connection or session

- [Wire protocol](protocol.md), [shared wire schemas](happy-wire.md), [realtime sync and RPC](realtime-sync-and-rpc.md) and [HTTP API](api.md).
- [Encryption boundaries](encryption.md), [user identity](user-identity.md) and [permission resolution](permission-resolution.md). The app-side examples in the permission guide use the historical React Native client.
- [Session events](session-protocol.md) and [Claude launchers, deduplication and restarts](session-protocol-claude.md).
- [Native relay voice entry points and historical client design](voice-architecture.md), [voice access and rate limits](paid-voice.md) and [agent connection calls](agent-voice-call.md).

### Find design and research material

- [Chat list scrolling](chat-list-scrolling.md) and [layout core](layout-core.md).
- [Product analytics](product-analytics.md), [event catalog](analytics-catalog.json), [user research](current-community.md) and [third-party services](3dparty.md).
- [Roadmap](roadmap.md), [plans](plans/) including the [provider envelope proposal](plans/provider-envelope-redesign.md), [research](research/), [experiments](experimental/) and [design records](superpowers/).
- [Competitor studies](competition/) and [their storage conventions](competition/AGENTS.md).

## Conventions
- Check the linked package for current paths and field names. Historical plans and removed client examples retain their original paths.
- Examples are illustrative; the canonical source is the code.
