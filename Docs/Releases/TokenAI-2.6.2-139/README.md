# Token AI 2.6.2 (139) — TestFlight release

## Changes (on top of 2.6.2 (138))

- **Speed: expert cache envelope raised to 3/4 of spare (floor 1 GiB).**
  The sibling app measured 10.29 tok/s on this same model with a 2.88 GiB
  cache; our half-of-spare envelope left ~1984 MB on the table. Auto and
  manual picks now use 3/4 of the smaller spare (tier caps unchanged:
  3.25 GiB on 12 GB iPhones, 4 GiB on 16 GB, 8 GiB on 24 GB+; hard refusal
  below 256 MiB spare unchanged; bridge auto-drop-to-0 on init refusal
  intact). Unit test updated
  (`test_ggufPerformanceTuningMoECacheOverrideClampedToSafeEnvelope`).

## First on-device numbers (iPhone 19,3, 12 GB, thermal nominal)

- Load: `moeCacheMB=2944` (was 1984 in 138), load footprint 3.67 GB,
  generation peak 4.06 GB.
- **8.35 tok/s (msg 1) / 9.29 tok/s (msg 2, long run)** — best measured;
  prior best on 136 was 7.58/6.89 with thermal serious, and 9.06 on 138.
- Headroom after the long run: 2.38 GB under the current 6.44 GB effective
  limit — safe but tight; see the profile note below.

## The remaining speed blocker is portal-side, not code

Diagnostics show `increased-memory-limit: signature yes, profile no`, so
iOS grants a 6.44 GB effective limit instead of ~8.5 GB. The uploaded IPA's
embedded profile **does** contain the entitlement (verified post-export);
Apple's TestFlight re-provisioning regenerates the profile from the App ID's
portal-enabled capabilities and drops it. The ASC API's capability list does
not cover the kernel memory entitlement (CLI cannot create it), so this is a
one-time portal action:

> developer.apple.com → Identifiers → `com.token.TokenAI` → enable
> **Increased Memory Limit** (Kernel) → save.

With the capability enabled, the next TestFlight upload regenerates a profile
that grants it: the effective limit returns to ~8.5 GB, `kvGrowthBudget`
recovers (it shrank to 268 MB on 139), and the expert cache can safely grow
beyond the current 2.94 GiB toward the 3.25 GiB tier cap — expected ~10+
tok/s steady, matching the sibling measurement.

## Verification

- Focused device suite: 23/23 pass (Qwen4SupportTests incl. the updated
  envelope test). IPA gate: 2.6.2/139, no Game Mode key, no BundledVLM,
  entitlements verified, 8 tokai_spec symbols.
- Upload committed; buildId `db1dbcdb-9a88-4591-a014-3eeaf59a060b`;
  `processingState: VALID`; `internalBuildState: IN_BETA_TESTING`; 15-locale
  notes attached (en-US carries the speed note; other locales carry the
  138 feature set which is fully present in 139).
- IPA SHA-256: `e8803614af4da93087d08982558b108b2db418abc66a195179b6ff58c0623784`
