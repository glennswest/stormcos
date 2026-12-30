# Work plan — moved out of CLAUDE.md

Kept here whole, newest notes as they were. Write new intentions here.

## Next — in order

### 2026-12-15 — #1735: kernel 7.3.9-300.fc45, passt, qemu

- Staged both through `stormcentral component stage`; neither needs code. passt golden-passt-78246ad67e24 and qemu golden-qemu-dcd13897a847: "unchanged … fits kernel 7.3.9-300.fc45 too: the same bytes (#1140)" (both lines captured; this also covers the qemu line not captured on #1731). No source change, so no sc-build.

### 2026-12-08 — #1732 (P1): C2NR0Q2 without /etc/stormcert/ca.crt since 12-05 — #1711 step 3's designed state, not a new defect

- The first boot without a CA was 17:05Z on 12-05, right after the master's #1711 step 3: the erase word `c2nr0q2-1711-3b` on `stormcert-data` at 17:03Z (master's comment on #1711, 12-05 17:28Z: "The guard held: no new CA, apiserver down"; the same again at 17:24Z). Every power-on since is the mint guard refusing on an empty tier-0, as designed. 14.16-flowsdn has no CA escrow (#1726 came later), so nothing restores the CA.
- The OS's syslog really stopped at 16:31Z (the install's last runtime lines), not 17:24Z: the 16:33, 17:05 and 17:24 boots sent only stormbootx's lines. That is #1729 (stormblock#804, golden-stormblock-8e7d60c6f58b staged, awaiting a release).
- Restoring the machine = a fresh install, the master's, after the owner's answer on #1711 (whether a one-time read-only ssh may read the console ring and erase-words.json first). Step 3 is re-run end to end once #1729's stormblock or stormcentral#2091 is in a release. No stormcos change; #1732 closed with this.

### 2026-12-07 — #1731: kernel 7.3.8-300.fc45, passt, qemu

- Staged both through `stormcentral component stage`; neither needs code. passt golden-passt-78246ad67e24: "fits kernel 7.3.8-300.fc45 too: the same bytes (#1140)". qemu golden-qemu-dcd13897a847 (qemu-system-x86-core 10.1.5-1.fc43): "unchanged"; a second stage printed no fit line, as the fit is only reported when first recorded. No source change, so no sc-build.

### 2026-12-05 — #1730: kernel 7.3.7-300.fc45, passt, qemu

- Staged both through `stormcentral component stage`; neither needs code. passt golden-passt-78246ad67e24 (passt-0^20261002.gcba3570-1.fc43) and qemu golden-qemu-dcd13897a847 (qemu-system-x86-core 10.1.5-1.fc43): "unchanged … fits kernel 7.3.7-300.fc45 too: the same bytes (#1140)". No source change, so no sc-build.

- 12-05: #1729 PASS sc-build-3cc01a67c8 at 0f8859b (stage stormblock@2024d1c: "logcast keeps the install's syslog collector"). Staged golden-stormblock-8e7d60c6f58b (release request #1690). Shipped, proof `on C2NR0Q2 syslog:the collector kept from the install` (a local reboot after the install; closes on it). The check is stormcentral#2092.
- 12-05: #1729 (P1) diagnosed from stormcentral's store. C2NR0Q2 forwarded runtime syslog during the claimed install boot (16:18–16:33Z: logcast named the collector from install-config.forge.yaml; stormpump 'syslog also to the boot's collector'). It forwarded nothing on any local boot after (16:34Z, 17:04Z, 17:23Z: only stormbootx's lines). On a local boot nothing names a collector: no claim, no media install-config, no stormpump.syslog=, and the install's isn't kept. pve nodes are claimed from forge every boot. Nothing to code in stormcos (PID 1 settles the collector before any unit; a site address can't be baked). Filed stormblock#804 (keep the install's collector in system-data, stormbootx's as a fallback, send from the default route's address) and stormcentral#2092 (fail install/reboot checks with no runtime line within a minute of Ready). Held #1729 --after stormblock#804. After it: stage stormblock, then the master's C2NR0Q2 local reboot proof. Neither issue's priority can be set from this token (403).
- 12-05: #1726 PASS sc-build-ec7aac2cbe at adcc8f6 (stage stormpump, stormblock, rustkube-apiserver, stormcert-escrow; mint-guard escrow cases on stormcert@0ee0edb: restored, same CA/CA key/SA key; escrow gone refused; never-erased checks on stormpump + stormblock; server --escrow). Staged golden-stormpump-027062bb03b4 (release request #1677) and golden-stormcert-escrow-74f107c9619e; rustkube-apiserver unchanged (a54dced76289). Marked shipped, proof `log:CA escrow present and verified`. The C2NR0Q2 erase → restore / escrow removed → refusal stays the master's, after #1711 step 3.
- 12-05: #1726 (P1) coded: stormcert-escrow blank (16M, data1, `[[data_slab.golden]]`, `?stormcert-escrow:/d/stormcert-escrow`), the stormcert unit binds it at /data/stormcert-escrow (optional), STORMCERT_ESCROW + STORMCERT_ESCROW_KEY=/system-data/stormcert/escrow.key; mint-guard.sh restore cases; stage checks (never named by a reset path; engine never names it). Filed stormblock#803 (drive apart from stormcert-data on a multi-drive non-pair node; prioritising it is stormblock's/the master's, this token can't). Next: one sc-build stage (stormpump, stormblock, rustkube-apiserver, stormcert-escrow), then stage the goldens; the release (compose --pick stormpump, apiserver, stormcert-escrow) and the C2NR0Q2 proof (erase word → `CA restored from escrow`; escrow removed → refusal) are the master's, after #1711 step 3.
- 12-05: #1710 closed (superseded by #1709): sc-cred seal grant removed (2e0fa90, 117b89e, 918cc12); sc-build-a1bc80e494 PASS (storage-rbac, forge-rbac on a real apiserver: sc-cred seal denied, stage rustkube-apiserver). Staged golden-rustkube-apiserver-a54dced76289 (#1678). #1716 (seed the sc-cred policy) is obsolete with it: for the master to close or for validate.
- 12-05: #1710 superseded: stormcentral#2054 retired sc-cred (files only forge-client:<name>; seal = engine forge-clients seal, #1709). Removed stormcos:credential-seal (scope:seal → destroy volumes); tests now refuse that grant. Then sc-build (storage-rbac, stormcentral-forge-rbac on a real apiserver, stage rustkube-apiserver), close #1710 as superseded.
- 12-05: #1709: stormcentral#2054 closed (2834aec). Code complete on all sides; live proof queued for the master on forge1 (needs forge1 powered on + the owner's admin sign-in), marked shipped. Close on the posted issue/verb/403/revoke-401/list outputs.
- 12-04: filed #1726 (P1): CA escrow volume + STORMCERT_ESCROW wiring for stormcert#205 (stormcert side built, 7652720). Not started; for the scheduler.
- 12-04 late: stormblock#791 closed (PUT/GET /api/v1/erase-word). Staged golden-stormblock-16c1669db6c6 (e642c8b). #1711 step 3 re-queued for the master on C2NR0Q2: install 14.15-flowsdn + that stormblock, PUT word id c2nr0q2-1711-3b, BMC reboot, GET last=done, stormcert-init refuses by the mint guard; re-marked shipped.
- 12-04: #1724 held --after stormcos-options#37 (catalog entry; needs the master's P1). Still the master's: a release wave. Close on its notes once #37 closes.
- 12-04: #1711 on C2NR0Q2 (14.15-flowsdn, master): step 1 (install mints) and step 2 (warm reboot keeps the CA) PASS; step 3 did not run: a BMC reboot boots the own disk, forge's install-config word never reaches it (stormblock#791, P0 asked). Re-proposed --after stormblock#791; then stage stormblock and re-queue step 3. Also seen: no syslog from C2NR0Q2 since the install, so a `log:` proof can't be read there.
- 12-04: #1724 acceptance (a wave composing) is the master's: `release wave` is 403 for this session's token. stormcentral's sort_picks leaves out picks absent from the spec before the #863 split check, so the wave at stormpump e6f0d5c832fd's spec (6e1bf9d) should compose. Close on its notes (irondirectory/dirop left out, fastetcd newest).
- 12-04: #1724 PASS sc-build-4c96e7a212 (stage stormpump: 14 carried, irondirectory/dirop left out). Staged golden-stormpump-e6f0d5c832fd (#1677). Closes when the next wave composes with no irondirectory#92 refusal and fastetcd at its newest; stormcos-options#37 needs the master's P1.
- 12-04: #1724 (P0, owner option 1): irondirectory + dirop out of image.toml (member, slab golden, carried); stage check refuses them in the spec and in stormpump's carried; build-goldens' stage steps kept for irondirectory#90's fix. Catalog entry: stormcos-options#37 (P1). Then: sc-build stage stormpump, stage stormpump; done when a wave composes without irondirectory#92 and fastetcd moves. **Later:** after StormKernel, irondirectory resumes #90 and one commit restores the three lines.
- 12-04: stormblock#788 closed (a186b5e0). Staged golden-stormblock-ddd18225e80b (stormblock@a11fccd ⊇ a186b5e0, a4446789). Re-queued #1711's C2NR0Q2 hardware boot with apiserver cc41f1aa1c44 + stormpump d7c9660e09fd + stormblock ddd18225e80b and the erase-word step 3.
- 12-03 late: #1711 proof reshaped by the owner on stormblock#788: step 3 = install-config erase word (boot-local erases stormcert-data before mounts; syslog `ERASE: done`, then stormcert-init's mint-guard refusal); step 4 dropped; a fresh install restores. Media's stormblock must carry #788: stage stormblock when #788 closes, then the master's C2NR0Q2 boot. Posted on #1711.
- 12-03: #1719 fa89215 PASS sc-build-498a68b00a (stage stormpump: sturun ro first, health.d/requests rw over it). Staged golden-stormpump-f92013544ea2 (release request #1677). Shipped with proof `on pvetest1 log:restarted by PID 1` (stormupdate testgolden.rs's line once a direct spec is proven back from assets.json/health.json): it needs stormblock-registry#280's registry gate to run on that install.
- 12-03: #1719 (P1, stormupdate#85): stormupdate unit binds `sturun /run/stormpump ro` first, health.d and requests rw over it (the console's pattern); stage check asserts the order and modes. Then: one sc-build (stage stormpump), stage stormpump; the gate proof (stormblock-registry#280's registry candidate Ready, revert Reverted on pvetest1) needs a release with that stormpump: shipped with a log proof.
- 12-03: #1711 marked `shipped` (--commit cdb8b68; apiserver cc41f1aa1c44 + stormpump d7c9660e09fd, release request #1678) so the scheduler stops re-handing it; proof `log:mint guard: this boot is an install; creating it` on the first test install carrying it. The refusal case stays the master's C2NR0Q2 hardware boot; a failure there comes back as a finding. #1717 marked shipped the same way (same proof).
- 12-03: #1709: wait-owner refused (409, #1680 owner-queue controller: session work), so going with the recommended A (precedent #1557). Filed stormcentral#2054 (#1996's issuer files CN=forge-client:<name>, O=stormcentral:forge-client:{read,map,seal}; revokes via stormcert's delegation route; last-used from the engine). #1709 proposed --after stormcentral#2054. sc-cred path (#1716, #1710, stormblock#773) left open, not dropped: retiring it is a separate call. No stormcos code change: the image is built and staged (0fdb98a43ee8+).
- 12-03: #1711 next step routed: staged golden-stormblock-92eb3bce42a3 (stormblock@b39b9ea ⊇ a4446789; 0fdb98a43ee8 was built from fe62312, before it). `wait-hardware` C2NR0Q2 with a release of apiserver cc41f1aa1c44 + stormpump d7c9660e09fd + stormblock 92eb3bce42a3: install mints; warm reboot keeps the CA; emptied tier-0 on a local boot → stormcert-init refuses by name, nothing created, apiserver down; restore → same CA. Closes #1711 and #1717 on that result.
- 12-03: #1711 cdb8b68 PASS sc-build-f760c11a6a (stormcert c1b5964): mint-guard 7 cases (local empty refused; install mints; diskless claimed mints; forge1 fallback refused; upgrade empty refused; local/upgrade full keep CA+SA). Staged golden-rustkube-apiserver-cc41f1aa1c44 (stormpump unchanged d7c9660e09fd); release request #1678. local-disk.json written by stormblock since 31e29476 (10-08). #1711/#1717 open only for the master's boot proof (release with cc41f1aa1c44 + stormblock ≥ a4446789).
- 12-03: stormcert#197 landed (c1b5964): a boot from the appliance mints only when /run/stormblock/local-disk.json says `none` (stormblock writes it there; the stormcert unit's sbrun mount covers it). mint-guard.sh: records in their own dirs with the report beside; claimed = local-disk none (mints); new fallback case = forge1's 13:47 record + local-disk failed (refused). Rebuild with ef83b6c's stage fix.
- 12-03: #1711 cce8efe FAILED sc-build-cf059e071c: no stormcert-agent in the staged apiserver. stormcert d148c6f did not compile (`from_ca_cert_pem`, rcgen 0.14; fixed in stormcert db1bb81, auto-filed stormcert#199), and build-goldens.sh's `( cargo build ) && for cp` swallowed it (&& lists are exempt from set -e), so an apiserver without its certificate plane was staged (11.24's failure). Fixed: the stormcert build and each copy now exit 1 by name. Rebuild.
- 12-03: #1711 resumed: stormcert#196 closed (649fcb7: an install whose `installed` adopted the data half is an upgrade, refused on an empty tier-0). mint-guard.sh gains the upgrade cases (empty → refused, nothing created; full → CA/SA kept). The fallback-diskless case (forge1's actual 12-03 path) was posted on #196 after it closed: filed stormcert#197 (P0 in text; my token cannot prioritize). Then one sc-build (stage apiserver + stormpump), stage apiserver. #1711 stays open for #197 and the master's boot proof.
- 12-03: #1717 (P1, stormcentral review finding forge-ca-forge1-1796324161: forge1 cluster CA 80e09bc1… → 6ea67670…) is #1711's incident, seen by stormcentral#2047's check at 18:56Z (no reboot or stormcert restart then on forge1-p2's syslog). stormblock#775's root cause corrects #1711: the 13:48 mint was a root-fallback **diskless** boot (torn data half, #1715), which the shipped guard allows as claimed. Added that case to stormcert#196 (with the upgrade case); SECRETS.md says what is not covered; corrected on #1711. #1717 proposed --after #1711 and closes with it. No image change here.
- 12-03: #1709 resumed (stormcert#188 and stormblock#772 closed). Seeded config to #188's contract: matches.subjectPattern on renew (^stormcentral$) and named-client (^forge-client:) (fixes #1712), refuseOverMaxDuration, delegate.revoke. Stage asserts updated; new deploy/test/named-client-policies.sh runs the golden's stormcert on its own policies (renew, issue, refusals, delegated revoke into root's CRL, retired). Engine CRL: tier-0 at /etc/stormcert (sbcert), tls_client_crl crl/root.crl, already in. Then: one sc-build (stage apiserver + stormpump, stormcentral-forge-rbac, engine-tls), stage; the forge1-class runtime proof (read/map/seal, other verb 403, revoke→401) needs a release on a forge-class node and stormcentral#1996's issuing path: the master's. Note: a second credential scheme (sc-cred-*, #1710/stormcert#189) exists beside forge-client:<name>.
- 12-03: #1709 c0ed49f: PASS sc-build-f3601b6c3d (stormcentral-forge-rbac, storage-rbac, stage stormpump+apiserver+stormblock: engine-tls node-CA CRL 401, named-client-policies, mint-guard). Staged golden-rustkube-apiserver-0fdb98a43ee8 + golden-stormblock-0fdb98a43ee8 (stormpump unchanged: d7c9660e09fd); release requests #1678/#1690. #1712 closed. #1709 open for the forge-class runtime proof (master's release + stormcentral#1996).
- 12-03 later: #1709 BLOCKED on an owner decision. stormcentral#1996 shipped its issuer (fc93a4e, live) for the *other* scheme: CN=sc-cred-<name>, O=stormcentral:credential (+stormcentral:scope:seal); stormcert#189 closed with its policy (seeding = stormcos#1716), RBAC = #1710, engine 401 = stormblock#773 (open). Nothing issues forge-client:<name> (#1709/stormcert#188/stormblock#772), so #1709's runtime proof cannot run as written. They also differ in scope: forge-client has read/map/seal each behind its own SAR and nothing else; sc-cred's map is the node-CA ordinary tier. Asked the owner: one scheme for forge1 (then retire the other's policy/RBAC/engine path), or both. No code until answered.
- 12-03: #1711 (P0, forge1's cold power-on minted a new node CA): proven from forge1's live TLS (read-only): :6443 and :9090 pairs issued by a **new** node CA, same CN forge1-p2.cluster.local, notBefore 13:43:40Z (backdated 5 min, minted 13:48:40Z); stormcentral holds the Nov 27 16:39:56Z one. `init` mints only when node-ca.crt.pem is absent, so tier-0 (kept stormcert-data, data half) was mounted rw and **empty** on a local boot (the root is ro; an unmounted /d/stormcert could not be written). Not the stormcert server's store (stormcert#183 ruled out: the forge-side store never holds the node CA). Done here: the `stormcert` unit sets `STORMCERT_MINT_GUARD=/run/stormblock/handover.json` (stormd passes it to every tier-0 writer) + stage check. Filed stormcert#190 (the agent refuses to create a node CA/node key/SA key unless handover shows install/flow_over or a claimed slab) and stormblock#775 (root cause; never a blank kept volume on a local boot; steps to restore forge1's old volume, which is the master's). Both P0 in their text: my token cannot prioritize/propose other projects (403), so the master must. #1711 queued --after stormcert#190. Then: one sc-build (stage check) + VM round: local boot with tier-0 emptied → refused, nothing minted; install/claimed → minted. Ships-with stormcert >= the guard commit.
- 12-03 later: #1711 resumed: stormcert#190 is closed (5b71ddd). The stormcos side is only the guard env (22ef4f5), because the agent ships *inside the rustkube-apiserver golden*, built from stormcert source at stage time (a source build, not a SHIPS_WITH pin). Added `deploy/test/mint-guard.sh`, which stage-build runs on the staged agent with stormblock-shaped handover records (Record in stormblock src/drive/handover.rs): local-only+empty → refused, nothing created; install and claimed → mint; local+full → CA and SA key kept. An install boot is claimed from forge (remote slab + `install`), so first boots still mint. Residual, not stormcos's: an upgrade boot carries `install`, so an empty kept volume on an upgrade would still mint (stormblock#775 covers why it was empty). Then: one sc-build (stage stormpump + apiserver), stage both, then the forge1 proof is the master's (install/boot).
- 12-03: #1711 eae9676: PASS sc-build-df7080163e (stage stormpump + apiserver; mint-guard.sh on the staged agent). Staged golden-stormpump-d7c9660e09fd + golden-rustkube-apiserver-d7c9660e09fd (stormcert at main ≥ 5b71ddd), release requests #1677/#1678. Open until the master's proof: a release with both on forge1 (or a test host), a local boot with tier-0 emptied refuses and mints nothing; an install still mints. forge1's Nov 27 CA restore is stormblock#775 / the master's.
- 12-03 later: #1711 re-queued: nothing new on the issue. The residual (an upgrade boot carries `install`, so the guard lets it mint) breaks the owner's "only a fresh install" rule. Filed stormcert#196 (P0 in text; my token 403s on prioritize): allow `install`/`flow_over` only when handover's `installed` report shows no adopted data half (adopted/kept/aside/migrations), and confirm with stormblock that `installed` is present when stormcert-init runs. #1711 proposed --after stormcert#196. On return: add an upgrade record case to deploy/test/mint-guard.sh (refused on empty tier-0, CA kept on full), one sc-build, stage apiserver. Runtime proof stays the master's.

- 11-26: #1655 (P1): 82-stormblock-crds re-copied at stormblock 42c6455 (Golden CRD + goldens, goldens/status on stormcos:stormblock-objects). VM PASS sc-build-8eb1837005; merged; apiserver stage; shipped. Gate check (a node service's 403 in the node log fails) → stormcentral#1830.

- 11-26: #45 (P2, a node proving its release): sc#187 closed (sc verify live). Nodes report incomplete: pvetest2 109 gaps (manifest golden rows have no digest: stormcentral#1742), pvetest3 3 errors (engine refused at the boot pass: sectionsystems#35, filed). Queued --after both; proof must be "result":"pass" (not incomplete).
- 11-26: #374 (P2, engine :9090 TLS): hold met (14.09 carries stormpump ≥539f800). Plain still ~3/s on pvetest2/3 by caller,route: vmimages address-derived (filed vmcloud-image-operator#103), sectionsystems (no [engine] in registry: master), 127.0.0.1 poller arrays/health/slabs/volumes /6s (unnamed; the six registry callers' 14.09 builds postdate the 11-24 edits), kernel-optional (stormpump#334: --request --data). stormcos: ironprom stormblock job + check-metrics → https (sc-build-4a855095ec, merged b94864e). Master noted (sectionsystems line, the 127.0.0.1 poller, priorities). Queued --after vmcloud-image-operator#103 + stormpump#334; `required` after plain stays flat.
- 11-26: #176 (P2, SA key cluster-scoped): built, unproven. No promote-test ever ran and there is no role=cluster record. Filed stormcentral#1856 (the master: three-machine record + one promote-test); #176 queued --after it, closes on its token step.
- 11-26: #1672 (rtbench stage deletion): not before the cutover. rtbench row still special (golden-rtbench-0a8459e4aae3 from stormcos f7f7ccb), stormrtbench#1 open. Parked on a probe (`release:rtbench>=42df1cb`, stormrtbench's head: holds only once the wave builds rtbench from stormrtbench; `--after stormrtbench#1` was refused as circular, since that issue waits on this one). Then check row=tree and its golden from stormrtbench, delete build-goldens.sh §rtbench + stage-build.sh's rtbench block, keep image.toml's volume/slab/carried and the carried-not-mounted check.
- 11-26: #64 (P2, metrics at every level): re-measured on 14.09. pvetest2 (flowsdn, flowsdn 51f036c ≥ f7097dc) had 4 missing: stormlb job on 9104 (stormlb#30 moved it to 9111) → ironprom-node.yml + check 9111; cadvisor guarded off-node → per-container/NIC from the scraper; console now https + credential → guarded; flavour from the agent's series (cilium_host gone). stormfw#20 filed (policy names 9104). sc-build sc-build-d13fe8d8c4: 0 missing on both. Merged 9215bb6. Shipped with proof up{job="stormlb"}=1 on any:pve; needs the master's `component build ironprom --force` (token refuses).
- 11-26: #1663 (P1, stormfw mgmt/admin networks): stormfw.sh passes STORMFW_MGMT_CIDR/ADMIN_CIDR from env.d/stormfw (IPv4 only, bare → /32, bad said and dropped, empty unset; stormfw's clap IpNet refuses junk → no firewall). install-config `firewall.mgmtCidrs/adminCidrs`. Apply stormpump#332, schema storminstall#52, test installs stormcentral#1853 (priorities are the master's: the token refuses other projects). Stage test added; sc-build PASS sc-build-38a3e7bb34; merged cea5eaa; staged golden-stormpump-fc13293233a1. Open for the end-to-end check, queued --after stormpump#332, stormcentral#1853 and an install of cea5eaa on pve.
- 11-27: #1685 (P1, pvetest2 OOM, 10 GiB unevictable during test-stormvm-medium's restore, apiserver killed at oom_score_adj 0): triaged — stormvm#160 (find/cap the unevictable), stormpump#339 (boot.d oom priority + pressure logging), rustkube-node#484 (pods by priority class). stormcos: set unit OOM priorities after stormpump#339. Queued after #339 + stormvm#160.
- 11-26: #1684 (P0, kernel 7.3.6-300.fc45: passt, qemu) **closed**: restage found the same bytes; stormcentral recorded 7.3.6 in both goldens' also_kernels (#1140). Its P0 close check ignores also_kernels: https://github.com/glennswest/stormcentral/issues/1878.
- 11-26: #1665 (P1, control plane into the root, option A): step 1 merged f78128c — manifests in the stormpump root (lay_cluster_manifests; apiserver golden's copy byte-identical), apiserver pod mounts them ro over manifests.d; ships-with both ways. sc-build-bbc514087f PASS; staged stormpump/rustkube-apiserver 8d88c56d7387 (#1677/#1678). Queued --after-install f78128c@pve. Left: cert plane + stormcert golden (stormcentral#1846), kube-* pods from STAGE_IN (stormcentral#1859), then delete §rustkube after the flip.
- 11-26: #1512 (P3, sctp.ko) **closed**: 14.09 carries modules 03adcf1 (sctp.ko from kernel-modules-extra, socket alias) and a stormpump root without `blacklist sctp` (4021289); installed and passed on pvetest2/3 (7.3.4-300.fc45). Held open it was a circular wait with flowsdn#457; the runtime proof (an SCTP Service) is flowsdn#457's, now waiting on stormcentral#1631 only.
- 11-26: #1659 (P1, stage mode retired): the master chose **A** (the stormpump root is stormcos's content golden). Step 1, fastetcd's static pod: the stormpump stage generates etcd.json/.env from $STAGE_IN/fastetcd (gen-static-pod.py <out dir>); static-pod.sh prefers the root's copy. Needs stormcentral#1859 (stage_inputs stormpump += fastetcd). sc-build-371b3c6441 PASS; merged 2b2b4df; #1667/#1665/#1666 proposed; #1659 queued after them + #1859. Next: #1667 stormpump-bin, #1665 control plane, #1666 mirror namespaces; then the deletions #1661/#1664/#1668-#1672 after each flip.
- 11-26: #1662 (P0, 14.08 tombstoned): #1652's units were `domain task` with mount lines; stormpump binds mounts only into containers, so /mnt was empty → containers (as ssh-keys), and the script sleeps when done (stormpump restarts every exit). bootd-exec.py now refuses a task with mounts and resolves `bash /mnt/x` through the mount's volume. sc-build PASS (flavour-cleanup.sh + ONLY=stormpump stage, sc-build-19dab91bc7); merged e1a87e2; staged golden-stormpump-1b28a0582f46 (#1504); #1652 and #1662 re-shipped --commit d9f10f1, proof storm-node/stale-nodes-{node} Running on any:pve.
- 11-26: #1652 (P0, flowsdn over a kept cilium data half: C2NR0Q2, forge1): rustkube's prune can't reach objects its inventory never recorded. 45-flavour-cleanup (fedora root, curl + build-time path list, after apiserver, masters; the sc on the VM had no `delete`): flowsdn node deletes the apiserver golden's cilium docs (not CRDs); cilium node deletes flowsdn's by name. Test flavour-cleanup.sh (real rustkube + sc). Asks 2/3 (flowsdn logs under app=flowsdn; a pve gate flowsdn-over-cilium case) are flowsdn's/stormcentral's. + server8 (master 11:00): a kept earlier install's Node under another hostname (overlapping pod CIDR) → `stale-nodes` (roles=sno) retires other Nodes once its own Node exists. Owner: QA re-runs use --wipe; this stays open for the real fix.

- 11-26: #1644 (P0, every push 500s): stormcos:registry-engine + `delete` on exports. VM PASS sc-build-a292f46956; merged; apiserver stage; shipped. #1452 back in line on wip/1452-release2 (5197c24, re-run pending).
- 11-26: #1452 (P1, projects release 2): release 1 is on the test machines (14.06 at cbd1155 ≥ 8b32dd0). wip/1452-release2: 16 twins dropped; 5 hand-over twins kept (stormcluster's accounts + engine_account are bare kube-system names); grants ahead in the projects (stormcluster-tokens ×5, vmimages-lease); stormcert-cabundle → storm-cert; stormgit-certs foreign (stormgit#92); kube-system-identities.py (fails on main). Then: the master's [service_tokens]/lease_namespace edits, release 3 drops the five. Re-merged with main (04caa43: #1652's tasks → storm-node). VM PASS sc-build-cb0bff8c98 (18 rustkube tests + kube-system + stage). Merged 1d73766; staged apiserver/stormpump/rustkube-node d4f0b7fb931d; shipped (proof: storm-cert/stormcert-cabundle). Master's three settings posted on #1452; release 3 = #1658 (wait-owner --until them).

- 11-26: #1237 (P1): the evidence fixes are all in 14.06 (stormcluster 6e6f337 >= f1de3f6; stormpump 6afc02b >= b2b15c3, kernel log forwarded after hand-over; stormblock 79bf702 >= 2c773dad, oom_score_adj -1000 + the >50000-mounts warning). No nextnfs-operator run since 11-19. tmp/1237-collect.sh was lost: now deploy/test/node-wedge-collect.sh. Reproduction is the master's (another project's suite + ssh): wait-owner --until it runs. #1479 (engine from tmpfs) still open.

- 11-26: #802 (P0) handed again: nothing to build. stormcentral#1222 (open; mints + prints the admin password) is held --after stormcos#802, so --after was refused as circular. Asked on stormcentral#1222 to drop that stale hold (contract is docs/ADMIN-LOGIN.md, done); #802 wait-owner --until stormcentral#1222 closes. sc#27 open (not needed to close); stormcentral#807 closed. Then: sign in, admin format, storage-admin user, stormdrive admin_gate enforce (master's edit).

- 11-26: #842 (P0): nothing to build; 14.06 carries stormcluster 6e6f337 (>= ea9f18c) and the bind; stormcentral#1575 closed. Last paired run 8da0423770 (12.97). wait-owner --until the master runs the paired cluster-test on 14.06-flowsdn+ (step 'the image pulled from the seed').

- 11-26: #1045 closed: check-metrics on pvetest1 (14.06-flowsdn, flowsdn 4bc9748 >= f7097dc): network: flowsdn agent up, flowsdn_build_info present, controllers_failing 0, unreachable_nodes 0 (sc-build-7571653dcc). Remaining MISSING rows are cadvisor#3, cadvisor#29, stormlb#12/#367, stormconsole#41 (#64 stays open).

- 11-26: #1645 (14.05 gate: registry seal 401 '[management.kubernetes] is not set'): not stormcos config (00-stormblock sets STORMBLOCK_KUBE_*). stormblock#430: KubeAuth::from_config reads the CA once at start; ca.crt is minted later on first boot, so review is off for life. Seen on pvetest1/3 at 02:53Z (stormcentral logs). Held --after stormblock#430 (P0 asked; my token can't). Nothing to change here. stormblock#430 fixed be08eb02; staged golden-stormblock-39399c969c6b (stormblock@79bf702); shipped (proof: engine log 'the apiserver's CA … is read').

- 11-25: #1643 (P0, 14.04 gate: media/fedora:44 never lands): the engine reviews a non-golden volume DELETE as ordinary `delete` on volumes (stormblock ordinary_review_attributes); stormcos:registry-engine had only `destroy`. Added `delete` on volumes (no name scope: UUIDs). registry-images-rbac.sh checks it and refuses drives/slabs/arrays delete. VM PASS sc-build-552fbb4f30; merged b2fad28; apiserver stage 04fb5730c417; shipped.

- 11-25: #143 step 2: master did the cadvisor registry row (scraper token on both APIs, stats /healthz/collecting); G = golden-cadvisor-eeeac97e921e (not 1d1961dfbab3: built with no APIs). wip/143 merged with main, SHIPS_WITH cadvisor>=eeeac97e921e; VM PASS sc-build-ffda7f165a (cadvisor-rbac, ironprom-node, aggregated-apis, stage). Merged ce3887b; apiserver stage f06c26825bd6; shipped (proof: metrics.k8s.io nodes usage). ironprom build after ce3887b is the ironprom session's/master's (403 here).

- 11-25: #1542 (P3, stormgit-tls Secret): stormcert#179 and stormcos-options#32 done. stormgit pair, kube-system/stormgit-certs, stormgit-secret (k8s-secret --wait-for-namespace); stage-build runs stormgit-tls.sh with the staged agent on rustkube (waits with no ns, waits on 403, writes once the option's Role is there). VM PASS sc-build-7f7e1e4abb (29d272d). Merged, apiserver stage, shipped.

- 11-25: #1637 (P1, update.storm.io through the aggregator): merged fix/1637-update-api. 99-stormupdate-api.yaml (Service storm-update/stormupdate no selector 443->9087 Local; APIService v1alpha1.update.storm.io EnsureExists; reconciled SAR create + storm-update endpoints for stormupdate, verbatim rbac at 25d3753), 95-apiservice-cabundle.yaml (kube-system/stormcert-cabundle get/patch the two APIServices by name), apiserver golden: stormupdate serving pair, stormcert-cabundle token, apiservice-cabundle (k8s-cabundle, stormcert#178) for both APIServices. Test aggregated-apis.sh. VM PASS sc-build-16cedceea4. Merged 047e3c2, apiserver stage c78f87d57112. wait-owner --until the master's component edit + build. Left: the registry's [aggregated] block for stormupdate (admin/master only; refused 403 here) + a stormupdate build, then the live check. storage-rbac.sh fails on main's existing roles (#1556), not this.

- 11-25: #1557 (P1, image.openshift.io APIService): the owner-queue controller sent it back as session work, so I went with the recommended A. Part 1 merged 7f36ca9, staged apiserver+stormpump 15d5115f0503: front-proxy-client pair (node CA, CN front-proxy-client), apiserver --proxy-client-*/--requestheader-* (and it depends on the pair), registry.crt names registry.storm-registry.svc, 10-registry SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES. VM PASS sc-build-5393d225f8. Part 2 (Service storm-registry/registry no selector + internalTrafficPolicy Local, APIService v1.image.openshift.io, Role endpointslices for both registry SAs, SA + ClusterRole get/patch apiservices resourceNames for the caBundle injector) is on wip/1557-apiservice (35db32f; APIService EnsureExists so Reconcile doesn't wipe caBundle), held (propose --after) after stormcert#178 and stormblock-registry#255 (filed; P1 asked, my token can't prioritize). Also check that flowsdn routes a ClusterIP from the apiserver's host netns. wip/1557 merged main (bc08e9c): its injector SA/role dropped (95-apiservice-cabundle.yaml has it); stormcert#178 closed, so only stormblock-registry#255 holds it. 11-25 later: stormblock-registry#255 done (v0.92.0, golden 374dc3b30b16): part 2 + SBREGISTRY_PUBLISH_SERVICE, get nodes, apiserver SHIPS_WITH registry>=374dc3b30b16; aggregated-apis.sh covers it. VM PASS sc-build-46da30e53d; merged bb5dc69; staged apiserver+stormpump 0a791cf8688b; shipped (proof: api /apis/image.openshift.io/v1/images ~ ImageList). Watch: flowsdn ClusterIP from host netns on that install.

- 11-25: #1632 (P1): `stormcos:stormlb` gains routes list + routes/status patch (stormlb#48). VM PASS sc-build-4d7d38adaa; merged 7dda3c1; apiserver stage 936c749dcfa4; shipped (proof: clusterrole names routes/status). wip/1491 still carries the same rules: on merge, take main's 85-stormlb.yaml and stormlb-rbac.sh (rebased locally, force-push refused). #1629-#1631 closed (stale; same tests PASS sc-build-aeb27d911e).

- 11-25: #1634 (14.00-flowsdn, and 14.00 on pvetest3, failed `checks`: "sbregistry answers :5100/readyz"): not stormcos. stormcentral's #136 probe asked plain http while the 14.00 registry serves TLS on :5100 (stormcentral#1758, fixed 364cb78, closed). The newest stormcentral golden (cbb39237e6e5, from d564c650e) does not carry it; the gate re-runs 14.00 once a stormcentral golden with 364cb78 is installed (master's). Nothing to change here. Closes on a clean 14.00-flowsdn install.

- 11-24: #828 re-asked (wait-hardware forge1): the 12.97 install (forge1-1795371455) ended at 'local disk', so forge1 has booted only its network boot: 7.3.4 kernel, modules 1.7 s, boot-ok 'network boot, nothing to mark', v57 laid tries 3. No warm reset done yet. On return: each reset's boot in :9094/api/v1/history/boots + console SELECTED/boot-ok marked, then close.

- 11-23: #1559 (secret sweep, 4 fixtures) fixed in c36c40c, made at run time, no allowlist; VM PASS sc-build-55608b1753. Closes on the next nightly sweep.

- 11-23: #647 re-parked --until the master's `component add node-logs` + -logs drops + node-logs stage (not registered yet).

- 11-23: #1477 re-parked --until the master's `component add rtbench --kind special` (not registered yet); then merge wip/1477-rtbench + stage rtbench stormpump. stormpump#295 open.

- 11-23: #374 re-parked --until the master's six engine-TLS registry edits (export shows none done; #1546 shipped). Same controller issue, stormcentral#1684.

- 11-23: #241 re-parked --until the master's stormcluster [service_tokens] edit + build (card removed by the owner-queue controller; stormcentral#1684).

### 2026-11-19 — #902 (P1): install-time storage layout

- Contract done 11-10 (STORAGE-LAYOUT.md). Pieces all closed but stormconsole#328 (P2). Seen: pvetest3 4/4 legs, set p1 over 4, ok; forge1 3 drives (2+1), sdb = stormblock#626 (P0), join = #599. Missing: each-drive and degraded boots → filed stormcentral#1479 (P1; master asked to prioritize). Doc status section. Held `--after` stormcentral#1479.

### 2026-11-19 — #1043 (P0): the registry.storm.io Image CRD and the registry's apiserver identity

- 95-registry-image-crd.yaml (stormblock-registry deploy/crd at 7f91303, + addon label). 95-registry.yaml: SA kube-system/registry; ClusterRole stormcos:registry-images (images get/list/watch/create/update/patch, images/status get/update/patch) bound to it, and a binding to rustkube's system:registry (#325; rustkube#333 adds registry.storm.io there too). stormcert-sa-registry mints /data/stormcert/registry.token. 10-registry: SBREGISTRY_APISERVER=https://127.0.0.1:6443, TOKEN_FILE /etc/stormcert/registry.token, CA /etc/stormcert/ca.crt, `share uts` (node name = hostname, as stormport). Stage checks; deploy/test/registry-images-rbac.sh on real rustkube (CRD served, SA creates an Image and updates its status, no delete, no other namespace's secrets). VM, stage apiserver + stormpump, `shipped`. #905 adds storage-admin to the same SA.
- **VM PASS 362b5bf** (registry-images-rbac on real rustkube: create/list/status/printer columns, no delete/secrets/bind; system:registry served; console-users-rbac, slab-fits, stage stormpump + apiserver). Staged b862e2223dad (apiserver), a73d28b34834 (stormpump); `shipped` (proof: ImageList).

### 2026-11-19 — #176 (P2): sa-token across masters

- Nothing to change here (rustkube#298 reload, stormcluster#38 keypair). Proof = stormcentral#1272 promote-test's token step, never run live. Held `--after` stormcluster#110 with #47; master told one run closes both. Commented.

### 2026-11-19 — #47 (P2): joining nodes

- No stormcos code left. Join shown (stormcentral#360). Master-reboot proof = stormcentral#1272 `testhost promote-test` (trio, 1 → 3, reboots), never run live. 12.92 pair form failed (stormlb :9103 refused; stormlb#30, stormcluster#110, in 12.93+; stormcos#909 docs). Held `--after` stormcluster#110; master asked by note to run promote-test after. Commented.

### 2026-11-19 — #523 (P0): control plane health; the ≥ 320 MiB fastetcd reboot proof

- Code done (a42e7dd: no stormd liveness; stage check). The pve proof (stormcentral#1169) can't reach 320 MiB: a 1 GiB fastetcd-data stops at its reclaim mark at ~240 MiB in use (fastetcd#182). **wait-owner** on the size: A 2G data + 6G backup, data_slab 20G (recommended); B keep 1G and prove on the Dell only; C grow per node day 2.

### 2026-11-19 — #1042 (P1): registry-data is 4 GiB on every node; a forge-role node filled it in a sync

- The image's 4 GiB stays (the data slab reserves a blank's full size in slots; the image's slab is 16 GiB with ~47 MiB left). The size for the role is set on the node, day 2: stormblock v24.26.0 (#655) grows a volume in place through its object (`PATCH /apis/storage.storm.io/v1/volumes/registry-data` on the engine's :9090, `spec.sizeBytes`, thin, ext4 grown online where the engine sees the mount). The registry already holds the engine's URL and token (10-registry unit), and it alone knows a sync's bytes, so the grow is the registry's: file on stormblock-registry (grow before a sync, bounded by the data slab; RegistryDataFull). stormcos: docs (STORAGE.md, FORGE.md, goldens.md), no unit change. Hold #1042 `--after` that issue; registry-side backpressure is stormblock-registry#193. Volume-per-blob after: stormblock-registry#187.
- **Done 11-19:** filed stormblock-registry#194 (P1 label; master asked to prioritize). Docs edb69cb (STORAGE.md day-2 grow, FORGE.md row, goldens.md, CHANGELOG). Master sent forge1's by-hand PATCH (128 GiB). #1042 held `--after` stormblock-registry#194; commented.
- **Back 11-19:** stormblock-registry#194 done in v0.70.0 (registry golden 5c2df491fc6d staged): the registry grows `registry-data` while syncs are held for space, capped by the data slab; `/healthz` says `registry-data: ok` or `RegistryDataFull: <why>`. No stormcos change (the node token it sends is enough). `shipped` on forge1 (the node that syncs; test machines don't, stormcentral#1478) with the healthz proof.

### 2026-11-18 — #1038 (P3): MigrationPolicy CRD

- 90-migrationpolicy-crd.yaml: migrations.kubevirt.io/v1alpha1, Cluster, upstream MigrationPolicySpec fields typed, unknown kept, /status, printer columns. migrationpolicy-crd.sh on real rustkube (policy whole, typo refused, list kind, the kubelet's system:nodes identity lists). Stage check, CLUSTER.md row. VM, apiserver stage, `shipped` (proof: MigrationPolicyList).
- **VM PASS 3045fd0** (migrationpolicy-crd on real rustkube, apiserver stage). Staged; `shipped` (proof: MigrationPolicyList).

### 2026-11-18 — #1032 (P0): stormblock grows claims; a VolumeSnapshotClass

- 45-storageclass.yaml allowVolumeExpansion true (comment rewritten), new 92-volumesnapshotclass.yaml (default, driver stormblock.storm.io, Delete). Stage check; storage-classes.sh on real rustkube (grow admitted, shrink refused, a class without the flag refuses; the snapshot class applied after its CRD). VM, apiserver stage, `shipped` (proof api storageclass allowVolumeExpansion true). rustkube-node#379 follows.
- **VM PASS 6a4dfe5** (storage-classes on real rustkube, storage-rbac, apiserver stage). Staged rustkube-apiserver; `shipped` (proof: VolumeSnapshotClass stormblock served).

### 2026-11-18 — #1030 (P0): stormcluster reads VMIs for the builder role

- 87-stormcluster.yaml: kubevirt.io virtualmachineinstances get, list (cluster-wide: slots subtract every VM). Stage check; builder-rbac.sh applies 87's roles and asks as kube-system/stormcluster (list/get yes, delete no, patch nodes yes). VM, apiserver stage, then `shipped` with #1029's proof direction (forge1 storm.io/builder ready).
- **VM PASS 1a123c3** (builder-rbac incl. stormcluster, worker-tokens-rbac, apiserver stage). Staged rustkube-apiserver; `shipped` (proof: node has storm.io/builder).

### 2026-11-18 — #1029 (P0): the builder role

- No `storm.io/v1alpha1` Machine kind exists anywhere; the issue says "Machine/Node". Using the Node, as OpenShift marks roles: label `node-role.kubernetes.io/builder` (sc/oc ROLES column), capacity `storm.io/builder` annotation {slots, cpuPerVm, memoryPerVm, golden, ready, inUse} written by the role's controller (stormcluster, the day-2 operator: file).
- Here: `97-storm-build.yaml`: namespace storm-build, group `stormcentral:builds` (stormcentral's forge-CA cert, as stormcentral:checks) with VMs/VMIs/PVCs/secrets/configmaps/events in storm-build, nodes get/list cluster-wide, nothing else. `deploy/test/builder-rbac.sh` on real rustkube. docs/BUILDER.md (the contract), CLUSTER.md row, stage check (manifest present).
- Then: file stormcluster (role: label → pull media/buildbox2, capacity annotation, off → ready=false drain), comment the contract on stormcentral#1457 (the group in its cert, reads the annotation, VM shape); hold #1029 after stormcluster.
- **VM PASS 3f982c8** (builder-rbac on real rustkube, storage-rbac, apiserver stage). Staged rustkube-apiserver. Filed stormcluster#115; contract on stormcentral#1457; #1029 held after stormcluster#115; P0 asked of the master.

### 2026-11-18 — #1027 (P0): nodes' VM backup store

- Ask: kubelet `--backup-store forge=<url>@forge1,token=<file>` on every node, with forge1's engine token. That token is the forge's admin credential (stormblock#107: deletes, exports, boothost re-point). Store URL/token are site data → install-config (`backupStores`: storminstall field, stormpump writes /state/config/backup/ 0600, kubelet unit binds it ro, BACKUP_STORES), never baked in the image.
- **Waiting on the owner:** which credential (A admin token everywhere, B per-node backup-only credential from forge1's engine, C read token); recommended B. Then: file storminstall + stormpump (+ stormblock for B), the kubelet unit bind/env here, stage check.

### 2026-11-18 — #1025 (P0): oc and kubectl → sc in the control container

- sc is laid only in the fedora golden (/usr/local/bin/sc; stormbox is in no release). Added `ln -s sc` for oc and kubectl, stage check (readlink = sc), CONTROL.md. argv[0] dispatch is sc's: filed sc#44. fedora stages only on the platform (clone + CLI goldens), so: platform stage of fedora, then `shipped` (proof: console oc get nodes). Issue closes on proof; sc#44 makes the names right.
- Platform stage golden-fedora-b368458b5d1f ("cli: oc, kubectl -> sc"); `shipped` (proof console oc get nodes).

### 2026-11-18 — #187 (P0): forge1 becomes the second forge

- Master's plan (#187, 11-18): phase 1 forge1 as a second forge (stormcentral `[build] forges`, its registry mirrors forge.g16.lo whole), phase 2 consumers one at a time, phase 3 cutover when the owner says stable. stormcos owes the forge roles as day-2 choices.
- Checked: forge on/off, claims, NVMe/TCP = engine `PUT /api/v1/forge` (stormblock#272/#287, on by default on an SNO); minismbd (#364 closed). Missing: the registry's mirror policy, only `replication.json` in its data dir (/data/registry/sbregistry on the data slab), which nothing on a node can write. Filed stormblock-registry#175 (GET/PUT/DELETE /v1/replication, live, kept). #187 held after it; P0 asked of the master. FORGE.md rows updated.
- On return: if #175 ships in a registry image, nothing more to build here (no unit change: the file path is unchanged). Doc the PUT in FORGE.md, and leave #187 to the master's phases (`shipped` is not ours; it closes on the cutover).
- **11-18 (back):** #175 done (v0.62.0) and whole-registry mirroring #177/#178 (v0.63.0, `kind: "*"`, `POST /v1/sync`); newest registry image golden-registry-3074c2d6596c = 2e79db7 = v0.63.0. No unit change. FORGE.md: the three calls for phase 1 step 2. Held --after-install registry>=2e79db7: then check `GET :5100/v1/replication` on that node and hand the phases (the master's) over; #187 closes at the cutover.
- **Verified live** on pvetest2 (12.93-flowsdn): GET :5100/v1/replication 200 (source none, file on the data slab), /v1/replications 200. Unauthenticated PUT reaches validation → #355 raised to P1 with the evidence. Steps posted on stormcentral#1452; #187 held after it (epic until cutover).

### 2026-11-18 — #1020 (P0): every node service in its own project

- Found: the mirror namespace is hard-coded in rustkube-node (mirror.rs `"namespace": "kube-system"`; kubelet.rs lists kube-system; system_claims, node_logs). stormcos holds ~22 service identities in kube-system (sa-token mints, 30 manifests), and components' code may use kube-system (leases, configmaps such as ssh-keys-<node>).
- Filed stormpump#243 (spec key `project <ns>` → assets.json) and rustkube-node#376 (mirror in that ns, default kube-system, prune old). P0 asked of the master by note.
- **Waiting on the owner:** the spelling (A storm-block/storm-drive, B storm-stormblock, C <c>-system; recommended A), posted on #1020, wait-owner.
- Then here: a Namespace manifest per service project; `project` on each boot.d spec; each service's ServiceAccount, its token mint (`<ns>/<sa>`) and every binding subject moved to its project; per-component audit of kube-system in their code (file each); stormcentral checks/proofs that name kube-system pods (file on stormcentral). One release, as recommended.

### 2026-11-21 — #1495: 3 minor findings

- c2e38020c9c3 add-component mounts → [mounts] list + template mounts (test 37/37); 95b91d6f2eb8 kernel-optional strips comments (+2 cases); cf33fae68b27 → stormpump#308 (verbatim copy). **VM PASS** sc-build-f0065ebdf2; stormpump stage requested; held after stormpump#308 for the CRD.

### 2026-11-21 — #227: sectionsystems merge reverted (data slab full)

- Registry placed sectionsystems; merged wip onto main (9b03cca) with SHIPS_WITH sectionsystems, but slab-fits failed: data goldens 20,497 MiB of 20G (-17). Reverted (422e118); merge kept at wip/227-sectionsystems = 9b03cca. Owner asked: A data slab 21G (recommended), B history_keep 200 + 32M, C no data volume. Lesson: run the image-spec/slab checks on the merge before pushing it to main.
- 2026-11-21: the master turned the wait down as session work, rec A. Reverted the revert (422e118) and grew [data_slab] 20G → 21G (image.toml, goldens.md, STORAGE.md). On wip/227-sectionsystems first: image-spec, slab-fits, cmdline-fits, stormpump stage; main only after they pass.
- VM PASS sc-build-3fa3e3150d (slab 20497 MiB of 21G, 1007 left; spec; cmdline; stormpump stage). main 9052896; stormpump stage 0087ab070357; shipped (proof: a sectionsystems Event in default).

### 2026-11-21 — #822 (P2): one stormd (A)

- Contract docs/STORMD-SHARED.md; phase 1 here (stormdbase_stage mkdir /.stormd + stage check). Filed stormcentral#1628 (builder /.stormd, compose member, link), rustkube-node#465 (bind into pods). Phase 2 here after #1628's member: volume stormdbin /pallets/stormd + mount /.stormd ro in every stormd container unit. Phase 3: specials' /stormd → link + SHIPS_WITH stormd.

### 2026-11-21 — #395: stormlb's identity

- 85-stormlb.yaml (storm-lb/stormlb, role per stormlb#37/#42 table), mint stormcert-sa-stormlb, stormlb-rbac.sh, stage check. **VM PASS** sc-build-d7ac9830ef; stage requested; shipped. Next stormlb#33 (registry token_file), then #76.

### 2026-11-22 — #1546: boot-ok over TLS

- stormpump#318 shipped `stormpump --request` (26bb1b6). boot-ok: eng() helper → `/sbin/init --request` with the node CA; plain wget only with no CA (said). Test: 4 TLS cases vs a TLS stand-in, run by the stormpump stage with the golden's sbin/init. VM PASS sc-build-7d0da6d85e (16 plain + 4 TLS cases; first run's probe hit pipefail, fixed b67a344). stormpump stage 65c110858934; shipped (proof: console 'the engine is asked at https://127.0.0.1:9090').

### 2026-11-22 — #374: engine :9090 TLS callers

- stormcentral#1603 closed → master's six-caller registry move unblocked; re-sent, card on #374. Filed #1546 (boot-ok.sh plain wget; needs a CA-verifying client) for before `required`. No such client in PID 1's root (busybox wget no CA; stormd curl no --cacert/headers) → filed stormpump#318 (request verb); #1546 held after it. Rest of the list unchanged (#64, csi, stormpump#201, stormbootx ≥ v0.36.0).

### 2026-11-22 — #241: shared/worker engine token for vmimages

- stormcos part done (5362d80, Role issues kube-system/vmimages). vmimages tokenFile done by master. Left: stormcluster registry `[service_tokens] accounts += vmimages` + build (stormcentral#1603 closed today, so the edit can round-trip). Master noted; card on #241.

### 2026-11-23 — #1553: zero-touch forge onboarding (stormcentral#1676)

- Doing: 99-stormcentral-forge.yaml (group stormcentral:forge → CSR create+get), deploy/test/stormcentral-forge-rbac.sh (SAR + real mTLS create/get/list), stage check. Waits: stormblock#731 (storage-admin binding?), stormcert#171/#129 (Policies in the golden), stormpump#320, rustkube#388; cluster-info anonymous when #1026/#81 close anon reads.
- VM PASS sc-build-61f2b95381 (stormcentral-forge-rbac: SAR + mTLS 201/200/403; apiserver stage). apiserver stage e49a72aeac65. cluster-info constraint posted on #1026. Held after stormcert#171, #129 (asked master P2→P1), stormblock#731. Then: Policies in the golden's stormcert config, the SAR binding if #731 chooses it, end-to-end proof on an EPYC forge install.
- 11-23 back: stormcert#129/#171, stormblock#731, stormpump#320 closed. Doing: [[policy]] x2 in stormcert-server.toml; storage-admin → stormcentral:forge; RBAC test (engine SAR cases); stage check (config + server seed line). SANs need stormcert#173 (filed: --node-names). rustkube#388 open.
- VM PASS sc-build-56c569c4d2 (RBAC incl. engine SAR; stormcert seeded both Policies at start). apiserver stage c4670ce78b2e. storage-rbac.sh stale → #1556 (own item). Held after stormcert#173 + rustkube#388 (asked master to P1 #173). Then: --node-names on stormcert-serving-stormblock, end-to-end proof.
- 11-27 (master: whole change, one build, ship): stormcert#173 + rustkube#388 closed. rustkube writes kube-public `system:bootstrap-signer-clusterinfo` (anonymous get cluster-info only) itself, so no manifest here. Doing: `--node-names` on stormcert-init (apiserver), -serving-stormblock, -stormdrive, -stormd; stage check (config + the image's agent minting with it). Then ONLY=rustkube-apiserver on a VM, stage, ship; proof stormblock#662's INFO line on forge1.
- VM PASS sc-build-d8602ffdbc (node-names on 4 units; image agent minted hostname+FQDN+192.168.8.186; vip-san). Merged e25ec53; apiserver golden-rustkube-apiserver-7551b8de6f99, release request #1678; `shipped` with proof `log:management TLS: .*names every address this node holds`. End-to-end forge proof is stormcentral#1676's.

### 2026-11-23 — #1551: one stormd, phase 2

- image.toml: stormd member in system1 + slab clone + `stormd:/p/stormd` (optional, like control-data #968). boot.d: `volume stormdbin /pallets/stormd` in 15-stormcert; the 18 `argv /stormd` units get `mount stormdbin /.stormd ro optional`. Stage check (ONLY=stormpump). Then stage stormpump; ship.
- VM PASS sc-build-25e3b0b34a (18 units); stormpump stage 6a86174b4966; shipped, proof `console:mounted: /dev/ublkb… -> /p/stormd`. Phase 3 = stormcentral#1628 (make the bind non-optional then).

### 2026-11-23 — #824: vmlinuz out of the modules golden

- Rest done 11-20 (fcbda0e). vmlinuz exclude + stage check on **wip/824-vmlinuz** (e328fd1), VM PASS sc-build-0ed381c3d3 (core 78M modules). NOT on main: running stormcentral 68169b9 lacks fe4af69 (#1572) and would ship no kernel. On the master's card; then merge, stage the kernel set, ship with the initramfs log line.
- 11-23: stormcentral runs 1c1628b (has fe4af69). Merged 03adcf1, VM PASS sc-build-d52cecba90 (kernel set + stormpump), kernel-set stage 599b3d657eb7, shipped (proof: console `Linux version …`).

### 2026-11-23 — #497: forge CA admin on the engine

- stormcert#124 + stormcentral#807 closed (cert issued, CN stormcentral). Engine side already in the stormblock image (28ac260/d4146ad, VM sc-build-e971bf03b4). No test machine up (all down/off). Shipped with proof `log:management TLS: tls_admin_crl is there now and taken up`; watch stormcentral's sbmetrics state on a forge1-enrolled node going ok.

### 2026-11-22 — #256: install-config files into the units

- Left from earlier: stormimds (VMs' default key) and the console sign-in. stormpump#165 done (/state/config/ssh every boot); stormpump makes bind targets (#102). Now: 40-services stormimds gets `volume imdsssh /state/config/ssh` + `mount imdsssh /state/config/ssh ro` (its default_authorized_keys path), stage check. Console half still waits on stormcentral#807 / #200 (auth on :9094).
- VM PASS sc-build-2cf80ebd68 (ONLY=stormpump + image-spec); stormpump stage 8609a88a2b34. #807 closed and #200 has auth on, so the console needs only the registry line `[api] install_token_file = "/etc/stormconsole/install/admin.token"` (the unit already binds /state/config/console there). On the master's card; then ship with a node proof.
- 11-23: card removed by the owner-queue controller as 'session work' (it's a registry edit, #829). Re-parked --until the master's edit; filed stormcentral#1684 (controller returns master-only steps to sessions).

### 2026-11-22 — #626 (P0): Dell warm-claim CNI stall

- Cause: cilium endpoint-create rate limiter (stormcos-cilium#38, api-rate-limit, unmade). #38 is held after #626, so --after is refused as circular (409); parked on a card for the master (re-propose #38 without the hold, P0). Then: hold after #38, copy its render, stage, prove on a Dell reboot.
- 11-23: card removed by the owner-queue controller (#1680) as 'session work'; propose/prioritize on stormcos-cilium 403, --after still 409. Re-parked with --until (the master's two commands); master noted again.

### 2026-11-21 — #1545: firmware manifest + stormdrive CRDs (stormdrive#80)

- Part 2: 82-stormdrive-crds.yaml = stormdrive deploy/crds.yaml at a634602 (v0.58.0, untagged) + labels; diffed, only Drive changes (spreadSpectrum, link.ssc, firmwareAvailable). stormdrive-crds.sh extended. VM PASS sc-build-b49e014751; rustkube-apiserver stage a4577fbf8131.
- Part 1 (/pallets/firmware pallet + stormdrive mount): no firmware goldens exist; ops #23 had auto-closed, reopened. Held after ops #23; then a firmware member + ro mount into stormdrive + stage check.
- 2026-11-22: ops #23 auto-closed again (body names only stormdrive#29), still no firmware golden. Continued as ops #269 (names open stormdrive#80); held after ops #269; told master about the closer.

### 2026-11-21 — #1512: SCTP autoload

- Master turned down the wait twice ("safe default, rec B, session work"). Applied B: `blacklist sctp` removed from stormpump's modprobe.d; stage check asserts no blacklist and the modules image's proto-132 alias. VM PASS sc-build-42208df161 (ONLY="modules gpu misc stormpump"; first run left gpu out, #1544 closed). stormpump stage 0e9d63d4c8b9. --after flowsdn#457 refused as circular (#457 waits on #1512); held --after-install stormcos>=4021289, master asked to re-hold #457 on the same install. Then hold after flowsdn#457 (the proof: its SCTP Service on a node).

### 2026-11-21 — #942 (P2): boot/install speed on SMR, in software

- Owner: no drive swap. Measured an X9 keep-data install from its console capture: ~70 s system-half replace (59 s silent carry of ctr-ct clones), flow-over 68→29 MB/s, 79 mounts in 4.5 s. Filed stormblock#723 (sequential carry + progress). stormcos levers: #647 (node-logs), #810 (tiers, shipped). Held after stormblock#723; the before/after is the master's install.

### 2026-11-21 — #1475: carry network-operator

- image.toml member + slab + carried, stage check 15. Registry needs goldens=["network-operator"], placement=["network-operator@system1"] (master). **VM PASS** sc-build-ad208f6229; stormpump stage requested; shipped. (wip/1477-rtbench: carried count 15 → 16.)

### 2026-11-21 — #647 (P2): node-logs, still on the registry

- Registry has no node-logs (card re-set with the exact steps; resumed early, stormcentral#1622). On return: re-apply the switch by reverting b5c7532/881f45a (the reverts) onto main, add the -logs members added since (ironprom #1019; sectionsystems if merged), rerun the stage checks, then SHIPS_WITH stormpump node-logs@>=<image>, stage stormpump, measure `N volume(s) mounted`.

### 2026-11-21 — #802 (P0) admin login umbrella status

- Done: stormpump#210, storminstall#28, stormconsole#266, stormcos parts; #200 shipped. Open: stormcentral#1222 (print on test installs), sc#27, stormcentral#807. Then: master sets stormdrive admin_gate = "enforce". Held after stormcentral#1222.

### 2026-11-21 — #200: console sign-in + TLS

- Master's registry edit + forced build done; golden-stormconsole-6a826c80c4c0 (0.41.0) built after it. Merged wip route (backend-protocol https) + SHIPS_WITH rustkube-apiserver stormconsole@>=6a826c80c4c0 + stage check. **VM PASS** sc-build-bc1f4bb482; stage requested; shipped.

### 2026-11-21 — #1477 (P2): real-time measurement assets

- Done: 48-runtimeclasses.yaml + runtimeclasses.sh (VM PASS sc-build-f86be2031c; apiserver stage requested). Per-machine isolation: stormpump#295.
- rtbench (realtime-tests + stress-ng) on wip/1477-rtbench, VM PASS sc-build-d374cf1c22 (131M). Card: master `component add rtbench --kind special`; then merge + `component stage rtbench stormpump` at once. Next: cyclictest and stress-ng goldens from signed Fedora RPMs (dnf download + rpm2cpio, closure from the RPMs, origins recorded).

### 2026-11-20 — #1489 (P1): aarch64 special goldens

- Step 1, stormpump: GOLDEN_ARCH=aarch64 allows stormpump; static aarch64-musl stormpump/stormport; Fedora aarch64 busybox (rpmkeys -K); no lib64 loader; stage check per arch (file + qemu-aarch64-static). x86 regression PASS (sc-build-c9bed4afd0); ring via zigbuild (aa0f993); aarch64 PASS after stormpump#294 + aed9b0d (busybox ls under pipefail) on sc-build-c7812c8f34; image needs stormcentral#1632 (stage --arch beyond the kernel set); held.
- Next: fedora-base/fedora (dnf --forcearch, sc aarch64), control plane + fastetcd (musl aarch64), stormblock/registry, network flavour; qemu/passt/c-h left out of the first arm64 release.

### 2026-11-20 — #665 (P1) arm64 umbrella status

- Done: #666, stormcentral#1118/#1153, stormblock#514. Filed #1489 (aarch64 special goldens; build-goldens refuses all but the kernel set). Open: stormbootx#172, stormnic-realtek#2, stormuefi#69, #671; owner's lspci on the board unreported. Held after #1489 + stormuefi#69.

### 2026-11-21 — #942: SMR boot/install speed in software (owner: no drive swap)

- stormblock#723 in v24.45.11 (208c5bac): sequential carry + progress line; image requested. #942 held --after-install stormblock>=208c5bac@any:hardware. Then measure from the X9 console vs the 02:48Z baseline: system-half replace (~70 s), carry MB/s, flow-over MB/s (62-68 → 29).

### 2026-11-21 — #1452: release 2 of #1240

- stormcentral#1536 closed (19f0f19), but the running stormcentral (24e6961) refuses `--after-install stormcos>=…`; no image with 19f0f19. #1240 still open (release 1 not on a node). Parked on a card (component build stormcentral, master asked). Next: `propose --after-install stormcos>=8b32dd0`, then the work once it's met.

### 2026-11-21 — #45 (P2): a node proves its release

- Verifier = sectionsystems (#49 shipped, #227 unit on main). Endpoint exists: GET :9103/api/v1/status. `sc verify` missing → filed sc#187 (gap; master asked to propose). #45 held after sc#187 + #49. 

### 2026-11-21 — #49 (P2): sectionsystems verifies the node (umbrella)

- stormcos's part = #227 (shipped today, main 9052896). Unit binds tier-0 at /data/stormcert and /etc/stormcert, so sectionsystems#13's default CA path exists. Shipped; proof: a default Event with reason VerificationPassed|VerificationIncomplete (Incomplete on network boot, sectionsystems#7).

### 2026-11-21 — #1543 (P1): stormraid v0.33.0 CRD (RaidBench of a set in service)

- 94-stormraid-crds.yaml = stormraid deploy/crds.yaml at v0.33.0 (c374b35) + addon labels (diffed: identical otherwise; only RaidBench changed). stormraid-crds.sh: set bench b2 (set/mode/maxIoPercent/scratchDevice, no drives), status.set + results[].members round trip. VM PASS ; rustkube-apiserver stage 1bbad731f029; shipped (proof: raidbenches CRD declares scratchDevice).

### 2026-11-20 — #877 (P1): stormfw on the node, part 2

- On wip/877-stormfw (9aeac22): image member + slab + /p/stormfw mount, 58-stormfw host task, deploy/node/stormfw.sh (node CIDR from uplink, pods 10/8, kubeconfig w/ tokenFile, --mode audit), stage check under the golden's busybox. VM PASS sc-build-4392ff127e (image-spec, slab-fits, stormpump). Waiting on stormfw's first image (master's build); then merge, SHIPS_WITH stormfw@>=<image>, stage, ship (proof: hfp default READY).
- 2026-11-21: first image golden-stormfw-33daf7d3340d (stormfw d2a1318; layout usr/sbin/stormfw + opt/stormfw/bpf/stormfw-boot checked against its build-golden.sh). Merged main into the branch, added `@@SHIPS_WITH stormpump stormfw@>=golden-stormfw-33daf7d3340d`. Checks PASS on sc-build-d14c60ebf9 (image-spec, slab-fits, stormpump stage). On main 2f1575c; stormpump stage fe0dcbed6067; shipped, proof on pvetest2 hfp/default ready:true.

### 2026-11-20 — #1488 (P0): stormraid v0.32.0 CRD spec.role

- 94-stormraid-crds.yaml from v0.32.0 (only spec.role changed); stormraid-crds.sh posts a node-data RaidSet (parity 0) and reads role back. **VM PASS** sc-build-8532463e8d; stage requested; shipped with the issue's proof.

### 2026-11-20 — #1474: registry provenance

- SRCFULL_<name> = rev-parse HEAD in the preflight; registry stamp stormblock-registry@<40>:<digest>. Readers checked: compose regex ok; stormcentral alias() keeps stormblock-registry. Stage check. **VM PASS** sc-build-49ca6f8a52: `stormblock-registry@ebbdbfb7bd17…:<digest>`. Stage requested; closed.

### 2026-11-20 — #811 (P2): kept DaemonSet pods keep old spec

- Cause: rustkube DaemonSet controller has no rollout (daemonset.rs: no revision hash, no RollingUpdate; updatedNumberScheduled counts stale). Filed rustkube#369 P1, fixed there at 0d1c85c; #811 shipped (proof: DaemonSet pods carry controller-revision-hash).

### 2026-11-20 — #1486: finding b1f023b660ea (ESP reuse)

- esp_volume: reuse only sealed+allocated; unsealed → discard_volume (exports withdrawn) and rebuild; failure deletes own volume; pre-seal: .EFI loader present, esp_tree_problems read-back, fsck.fat -n. Test esp-reuse.py (fake engine). **VM PASS** sc-build-e3537185aa (with esp-fat.sh). Closed.

### 2026-11-20 — #1485: review findings (sshd)

- 162f8cb1bd56 (stormcertdata) and dd10224337bf (share pid): already in the sshd spec since #968. e59ffd125534: fedora-base removes ssh_host_*; sshd-unit makes per-node keys in /srv/ssh-host (control-data), -h to sshd; /run without control-data. Test sshd-hostkeys.sh + stage check. **VM PASS** sc-build-3958dbc046; stage 351b23c83557; closed.

### 2026-11-20 — #1483: stormcert-renew helper = true

- One line + stage check (only helper). stormd parses without deny_unknown_fields; newest stormd golden d757285 has helper. VM PASS sc-build-057f5b9b92; stage requested; shipped (proof :9082 processes "helper":true).

### 2026-11-20 — #823 (P2): trim fedora

- Already gone via #968: locale, doc/man/info, python tests, dnf. Kept on purpose: python3 (#968 scripts/vendor installers), rpmdb (record), licenses, mstflint data (mstlink/mstreg read it). Done: 3 CLIs → links to /opt/stormcos/cli/<image> mounted ro optional from /pallets/{stormblock,registry,stormdrive} in fedora/sshd/console-tty1-4; hwdata oui/iab dropped. **VM PASS** sc-build-027b41e5bb (sc built in the job, INPUTS=sc): fedora 240M. Stage 186d75cbdd7f. Closed.

### 2026-11-20 — #822 (P2): one stormd

- Owner decision asked: A one mounted stormd image (recommended), B aligned copies for dedup, C leave. Changes the input model in the cross-project rules, so it's the owner's.

### 2026-11-20 — #1237 (P1): still unreproduced

- No nextnfs-operator run since 11-19; pvetest2 reinstalled. Filed #1479 (engine runs from its own ublk root, can never restart). Held after stormcluster#128 + stormpump#257; on return, card the master: `stormcentral test run nextnfs-operator shared --tag pvetest3` + tmp/1237-collect.sh.

### 2026-11-20 — #842 (P0) hand-off: proof blocked outside stormcos

- Paired test 8da0423770 (12.97) failed at seed pull: empty seed catalog → stormcentral#1575; 12.97 has stormcluster 3248344 < ea9f18c. Test machines' pre-check refuses all runs since 13:21Z: stormcluster :9102 breaks h2 (curl h2 decode error; http/1.1 200/401) → stormcluster#128 P0; stormlb registry config [metrics] listen auto:9104 vs probe 9111 → master asked to component edit (#909). Held after #1575, stormcluster#128, install stormcluster>=ea9f18c.

### 2026-11-20 — #824 (P2): prune the modules golden

- FW_MISC += dpaa2 netronome nxp liquidio vxge rtl_bt ti atmel; modsplit wireless(misc) += iio, touchscreen, usb gadget, dsa, can, kheaders; System.map excluded. vmlinuz: stormcentral reads it from modules golden (goldens.rs ~4442, silent skip) → filed stormcentral#1572; then drop it here. **VM PASS** 7.3.4-300.fc45 (sc-build-0c144a576b): core modules 96M + firmware 48M; stages requested; held after stormcentral#1572.

### 2026-11-20 — #661 (P2): deferred struct page init

- Owner said no to the kernel-ark MR; master retasked as 'carry it in our own kernel build', which doesn't exist (kernel goldens = Fedora's signed RPMs). Asked the owner: A don't carry (recommended), B build+sign our own kernel, C another Fedora channel. wait-owner.

### 2026-11-20 — #825 (P2): strip cni-bin, one libcrypto in flowsdn

- members/cni-plugins.sh strips after the sha check, provenance says so; flowsdn runtime: lib64 → usr/lib64 link first, /lib64 paths taken as /usr, box's libssl/libcrypto skipped, fetched pair copied -a (link + one file). Stage checks. VM: cni-bin 93→63 MiB (sc-build-4d4495ce71), flowsdn EDITION=flowsdn PASS (sc-build-9b2570863d). Stages fa586a98cdaf, 2a8717cc4f32. Closed (and spurious build-failure #1478).

### 2026-11-20 — #355 (P0): :5100 TLS + auth

- Ready: kubelet (rustkube-node#167), vmimages (#39), stormcentral (#1483 via registryAccounts → auth.json merge, stormpump#253), console (#104). Not ready, filed: stormupdate#55 (/v1/replicate, no CA), stormipmi#113 (minismbd.registry no caFile), stormcluster#127 (cluster-peers http, no credential). Held after them; master asked for P0.
- Then: stormcert mint `serving --cn sbregistry` (NODE_NAME, localhost, NODE_IP, 127.0.0.1); 10-registry SBREGISTRY_TLS_CERT/KEY=/etc/stormcert/sbregistry.{crt,key}; create /data/sbregistry/auth.json with no anonymous grant (PID 1 path /data/registry/sbregistry/auth.json) if absent; kubelet --registry https + --registry-ca; api catalog probe https + ca; client CA per stormcluster#127.

### 2026-11-20 — #810 (P1): start tiers

- stormpump#212 done. stormblock first=/run/stormblock/handover-state.json; rustkube-apiserver task gets `api healthz https://127.0.0.1:6443/healthz 1000 5 ca=/data/stormcert/ca.crt`; 14 services after=rustkube-apiserver; control plane + ssh/console/stormport/stormraid/stormupdate untiered. Stage check. Readahead list already covers stormcert (in the apiserver golden). VM PASS sc-build-027b41e5bb (start tiers 17 early / 14 after); stage 186d75cbdd7f; shipped, proof console 'stormdrive: rustkube-apiserver is up after'. (1st run failed: exact start-line greps for stormcluster/ironprom/stormrdp, fixed; 2nd run at 3b3d531 got no build slot in an hour, exit 75: rerun it); stage; `shipped` (proof the apiserver's healthz row in the console's health view; the HDD timing is the master's measurement).

### 2026-11-20 — #1469 (P0): finding ddc62177b282, compose's NVMe attach

- attach() matched /sys/block nvme* by nsid only (a local drive or another target's nsid 1 could be overwritten) and defaulted nsid 1. Now nvme_device_for(subsystem, nsid) also checks device/subsysnqn, skips path devices, and attach refuses an export with no nsid. Test deploy/test/compose-attach.py (fake sysfs: local nvme0n1 sorts first). **VM PASS 9499d59**; closed.

### 2026-11-20 — #1468 (P0): forge1 12.97 kept-data upgrade broke

- Cause: stormblock#700 (16 kept volumes with extents on slab 29edf745, nowhere → ext4 EBADMSG, stormraid exec fails, apiserver never listens). Filed stormcentral#1557 (name the failure, not 'no install report'). Master asked for P0 on #700. Held after both. Nothing in stormcos. **Closed 11-20:** stormblock#700 fixed in v24.42.0 (stage 7d0362c8f5c7), stormcentral#1557 done; forge1's kept-data retry on >= v24.42.0 is the owner's/master's, tracked on stormblock#700.

### 2026-11-20 — #523 (P0): fastetcd-data 2G (owner's A)

- Owner 11-20: A. fastetcd-data 1G → 2G, fastetcd-backup 3G → 6G, [data_slab] 16G → 20G (build-goldens, image.toml, STORAGE.md, goldens.md). No [process.liveness] left; the remaining ready_probes are start-order gates. **VM PASS cf8f50c** (slab-fits 47 MiB left, spec, both blanks); staged; `shipped` (proof: fastetcd-data Volume 2 GiB). Proof: the pve reboot with a ≥ 320 MiB store (stormcentral's step).

### 2026-11-20 — #47 (P?): joining nodes — closed

- Paired test 8da0423770 (pvetest1+2, 12.97): form 16 s, join Ready 12 s, one API, first pod on the worker. Closed with that. Found: stormcluster#126 (worker Ready before its cilium agent: 318 s first pod). The image step's failure is #842/stormblock-registry#187.

### 2026-11-20 — #458 (P0): service API rows

- 5 of 13 service declarations closed (cadvisor, stormimds, stormlb, stormstorage, stormupdate), 8 open; pvetest1's console still shows the same 8 rows (release lag). Nothing in stormcos. Came straight back (plain --after met by shipped declarations), so `shipped` with the proof a service row (container stormlb) on a node; reopens with what was seen if not.

### 2026-11-20 — #303: closed, superseded

- flowsdn#337's operator (64-flowsdn-operator.yaml in the golden's manifests/flowsdn.yaml) registers the 22 flowsdn.io CRDs with its own RBAC; stormcos applies nothing more. Closed (no queue item); releases flowsdn#478/#482.

### 2026-11-20 — #1466 (P1): ironprom scrapes stormraid

- ironprom-node.yml job stormraid at 127.0.0.1:9470 (stormraid runs on every node, --http loopback); check-metrics row (judged by up); METRICS.md row. The ironprom golden takes the file at its build (config_from): component build ironprom --force (the master's: my token builds stormcos images only; noted). **VM PASS 6c01569** (ironprom-node.sh: ironprom d42eb13 starts on it). `shipped` (proof on pvetest3: up{job="stormraid"} == 1).

### 2026-11-20 — #1017 (P?): stormraid v0.27.0's RaidSet CRD

- 94-stormraid-crds.yaml re-copied verbatim at stormraid 83b7e19 (v0.27.0's scrubEvery/integrity/members[].integrity, v0.26.0's conditions, #37's writeCache; covers #1015). stormraid-crds.sh: a RaidSet with scrubEvery + writeCache, the controller's integrity/member integrity/BitRot kept. VM + ONLY=rustkube-apiserver; stage; `shipped`.
- **VM PASS e03afd4**; apiserver staged f616befed570; #1017 `shipped`; #1015 closed into it (no queue item).

### 2026-11-20 — #1465: closed, not needed

- stormipmi starts on every SNO since #269 (`start stormipmi roles=sno`); its short suite passes 8/0/0 on pvetest1/2/3. Closed not planned; told stormipmi#17, stormcentral#659.

### 2026-11-20 — #1455: service clones born claimed (owner)

- On wip/1455-owner: 67 owners (namespace = the service's project; control plane kube-system; shared goldens none), compose-release.py passes owner, check-image-spec check 8. Not merged: forge's engine 24.2.2 < 24.39.0 refuses the field; stormcentral compose drops it → filed stormcentral#1540. Held after #1540 + #1049 (the forge upgrade card).

### 2026-11-20 — #1452 (P1): projects release 2

- Handed early (plain --after met by #1240's shipped). Must wait for #1240's proof (release 1 on a node). --after-install can't name a stormcos commit → filed stormcentral#1536; held by a card (Done when #1240 closes).

### 2026-11-20 — #905 (P1): the registry's engine admin verbs on its own identity

- Engine reviews a destructive call as `destroy` on the path's resource (goldens POST = create). Not storage-admin: new ClusterRole stormcos:registry-engine (destroy fstemplates/volumes/images/pallets/goldens, create goldens) bound to kube-system/registry (95-registry.yaml); 10-registry SBREGISTRY_STORMBLOCK_ADMIN_TOKEN_FILE=/etc/stormcert/registry.token; stage check; registry-images-rbac.sh SAR yes/no lists. VM; stage apiserver + stormpump; then #368's engine-audit rerun.
- **Paused 11-20 for P0s #1240/#385** with 41bfb9a pushed and its VM run in flight (tmp/sc-905.log: registry-images-rbac + ONLY="stormpump rustkube-apiserver"). On return: read it; if PASS, stage both, `shipped` (proof: the engine audit has no node-token registry calls), hand #368 its rerun.
  - **That run (41bfb9a):** registry-images-rbac PASS (the registry may destroy fstemplates/volumes/images/pallets/goldens and create goldens; not drives/slabs/arrays/forge/synonyms). The stage check failed: #1043's check wanted exactly two roles. Fixed with #1240 (d461b13 onward: it expects registry-engine and both subjects). On return: rerun `ONLY="stormpump rustkube-apiserver"` stage-build only.
  - **Resumed 11-20: VM PASS** (registry-images-rbac + stages, sc-build-78e38d2a5f); staged; #1246 closed; `shipped` (proof the role); #368 next (engine-audit rerun).

### 2026-11-20 — #368 (P2): drop STORMBLOCK_ADMIN_GATE=audit

- The proof run (stormcos_qa short 0d9dfce58c, pvetest1 12.95) has 63 node-token allowed-audit-only calls, all the registry's fstemplate seals/deletes (no admin token for it). Held after #905 (P1, the registry's storage-admin token). Then: rerun `stormcentral test run stormcos_qa short`, engine-audit clean with records → drop the env line, flip its stage check, stage stormpump.

### 2026-11-20 — #1242 (P1): stormdrive's HostBusAdapter + CardOperation

- 82-stormdrive-crds.yaml re-copied verbatim at stormdrive cdd6451 (6 kinds); 83-stormdrive.yaml controller rules = upstream's stormdrive-controller (hostbusadapters, cardoperations, their status). stormdrive-crds.sh: both served; stormdrive writes an HBA + status, may not create a CardOperation (storage-admin does), writes its status; bad op refused. **VM PASS 101806e** (first run: the #369 stage check still wanted 4 CRDs; updated). apiserver staged; `shipped` (proof on forge1 hostbusadapters).

### 2026-11-20 — #961 (P1): stormipmi reads the release's manifest

- Bind /etc/stormcos/release ro rslave into stormipmi (stipmirel), added to the #803 release-bind stage check. Its config key minismbd.manifest is the registry's (stormcentral#1399). **VM PASS 3532cf3**; stormpump staged; `shipped` (proof rowsFrom manifest); key asked of the master.

### 2026-11-20 — #774: closed, superseded

- Master 11-20: the first real update is #1239 (12.96.1 on forge1, stormupdate#38 A, #47). Closed not planned, pointing there.

### 2026-11-20 — #842 (P0): the registry reads stormcluster's peers

- stormcluster#28 writes /state/cluster/registry/cluster-peers.json. 10-registry: volume regcluster, mount ro optional at /etc/cluster, SBREGISTRY_CLUSTER_PEERS_FILE; stage check. Self is skipped by name = host name (share uts), so no LOCAL_HOSTS (boot.d env doesn't expand ${NODE_*} anyway). Worker's API (127.0.0.1:6443 has no apiserver there): filed stormcluster#124 (env.d/registry + the registry token on join). VM ONLY=stormpump.
- **VM PASS 9e91687**; stormpump staged; held after stormcluster#124 + stormcentral#1529 (the pair proof).

### 2026-11-20 — #385 (P0): the LB pool on the flowsdn flavor

- flowsdn#475 (agent does LB-IPAM + L2, no operator). Here: network-flowsdn/62-flowsdn-l2-announcement.yaml (FlowsdnL2AnnouncementPolicy, loadBalancerIPs true) and 61-flowsdn-lb-pool.yaml → /pallets/flowsdn/…/state/config/lb-pool-flowsdn.yaml, both flowsdn-only, after 60-flowsdn's CRDs; stage check. Filed stormpump#256 (write lb-pool-flowsdn.yaml from the same blocks). Then storminstall drops its warning.
- **VM PASS 558c7c4** (ONLY=rustkube-apiserver: both links, the policy, flavour-prune 29). apiserver staged; held after stormpump#256.
- **11-20:** stormpump#256 shipped (981050f). `shipped` (proof on pvetest2 flowsdnloadbalancerippools site; pvetest2 needs an lb_pool, master); storminstall#33 to drop the warning.

### 2026-11-20 — #1240 (P1): projects phase 2, identities into their projects

- Inventory in docs/PROJECTS.md (24 SAs: which project each; vm-migration, cilium, coredns, snapshot-controller stay kube-system). Token paths unchanged, so file readers need nothing; the code naming kube-system: stormcluster#120 (tokens NAMESPACE), stormupdate#49 (Lease/hooks), stormfw#6 (ConfigMaps), vmimages lease_namespace (registry config), and stormcentral#1524 (P0: its node-service pod reads break in phase 1 with rustkube-node#418). Then stormcos switches manifests + mints in one release, old kube-system SAs kept one release. Held after those + #418.
- **Back 11-20 (P0), all five closed.** Release 1 of the switch: tmp/switch1240.py added 21 SAs in their projects, the new subject beside the old in 40 bindings, 22 mints to the new identity; storm-fw/storm-fn/storm-sectionsystems as projects.toml [extra] (26 Namespaces); stage checks expect both subjects (and #905's registry-engine); 14 real-rustkube tests make the projects first (deploy/test/projects-ns.py). Release 2 (drop the old, the master's configs) after.
- **VM PASS:** 14 tests (sc-build-0c47a34cd5) + stages (8b32dd0, sc-build-e59b0a5494) after fixes (TLS strict, test namespaces, mint name, ssh-keys kinds). Staged; `shipped` (proof storm-block/stormblock SA); release 2 filed and held after #1240.

### 2026-11-20 — #1239 (P0): 12.96.1, forge1's first in-place update

- Pick list on the issue (service images changed since 12.96); stormblock/stormpump/stormupdate out (reboot). Recommended rustkube-apiserver out too: its newer images ship 82-stormblock-crds (Volume publisher on, a #1238 suspect, stormblock#689 open). Compose + `testhost update forge1 12.96.1` are the master's: wait-owner --action card. Checks: updatePath inPlace, in-place ok annotation, boot id unchanged.
- **11-20:** master ran `testhost update pvetest3 12.97` (12.96→12.97): failed BEFORE boot at stormupdate's pre-pull: the registry refuses 10 digest-pinned upstream refs naming a host other than peer forge (replication.rs source_of). 12.97 tombstoned wrongly. Filed P0 stormblock-registry#215, stormupdate#51 (skip unchanged digests), stormcentral#1532 (no tombstone pre-boot). Held after the three.

### 2026-11-20 — #1027 (P0): VM backup store for every node

- Owner (via master): B, a per-node backup credential minted by the store's engine, revocable per node; the forge admin token never leaves forge. stormblock#399/#400 closed. Here: kubelet binds /state/config/backup ro optional at /etc/stormcos/backup (kbackup) + stage check; INSTALL-CONFIG.md `backupStores`. Filed stormblock#693 (the credential), stormpump#254 (write token + env.d BACKUP_STORES), stormcentral#1522 (mint per install, install-config). storminstall for ISO sites later. **VM PASS e25da8f** (ONLY=stormpump); stormpump staged; held after the three.

### 2026-11-20 — #1020 (P0): a project per node service

- Owner: A (storm-<name without storm>; kube-system = control plane). Phase 1 here: deploy/node/projects.{toml,py} (rule + exceptions over build-goldens' specs; control plane + kubelet → kube-system, control container → storm-control, plumbing → storm-node), 08-projects.yaml (23 Namespaces), the kubelet golden's /etc/kubernetes/mirror-namespaces.json, test projects.sh + stage check, docs/PROJECTS.md. Filed rustkube-node#418 (mirror pods by the map), stormconsole#375 (admins see system projects). Phase 2 (identities/Secrets/Services/RBAC into the projects): a follow-up stormcos issue. **VM PASS 94021f3** (projects.sh; ONLY="rustkube-apiserver rustkube-node": the map in the kubelet golden). Both staged; filed stormcos#1240 (phase 2). Held after rustkube-node#418, stormconsole#375, #1240. **Closed 11-20:** #418 proven live (pvetest2 12.97-flowsdn: stormblock's pod in storm-block), #375 already the console's behaviour, #1240 release 1 shipped; release 2 = #1452.

### 2026-11-20 — #850 (P3): scsi_debug.ko for stormraid's real-kernel tests

- Fedora ships scsi_debug in kernel-modules-internal (not fetched). Doing: fetch it with the 3 (mirrors/archive/Koji/cache; a pre-#850 kernel-rpms input may lack it: said, not failed), signature-checked with the rest, extract only drivers/scsi/scsi_debug.ko* into the core modules golden (depmod indexes it). In every release (no test edition exists; it loads only by a privileged finit_module). Stage checks: kernel-rpms 4 RPMs incl. internal; modules has scsi_debug (dif parm, modules.dep). VM: KERNEL=7.3.4-300.fc45 ONLY="kernel-rpms modules".
- **Paused 11-20 for P0s #1020/#1027** with 6c0baa1 pushed and its VM run in flight (output tmp/sc-850.log). On return: read it; if PASS, stage kernel-rpms + modules, `shipped` (proof: a stormraid pi-scsi-debug run that no longer skips); else fix.
  - **Its run (6c0baa1) failed on ONLY, not the change:** `scsi_debug: from kernel-modules-internal-7.3.4-300.fc45`, kernel-rpms 4 kernel + 32 firmware RPMs, then `FAIL: asked for goldens not in ONLY: gpu` (the modules path builds gpu and misc too). Rerun with `ONLY="kernel-rpms modules gpu misc"`; close the build-failure issue that run filed if the rerun's command differs.

### 2026-11-19 — #1238 (P0): forge1 lost registry-data on the 12.95→12.96 upgrade

- registry-data blank identical in 12.94/95/96; engine 894cec0→a5f40df, registry 9290c51→65e2d21. Leading candidate: registry-data was grown 4→128 GiB by PATCH during 12.95 (12.94→95 upgraded an ungrown one, no loss). #672's /init sort key ruled out. forge1's forwarded log has only stormbootx lines. Evidence = forge1's engine (uuid/created, orphan, data-half log): not readable here. Issues for stormblock (root cause) and stormcentral (install record proves kept volumes + marker test) refused by the permission check: texts in tmp/1238-*.md, wait-owner --action card; master asked to keep forge1's volumes.
- **Back 11-19:** master filed stormblock#689 + stormcentral#1507 (both P0). Held after both; closes on #1507's marker upgrade. Related P0 stormblock-registry#205 (runaway grow to 15 TiB thin).

### 2026-11-19 — #1237 (P1): nextnfs-operator 'shared' leaves a pve node with no apiserver

- pvetest2 still failed: 6443/9090 refused; every other port (9094, 9091, 2381, 9096, stormd 9192…, 10250) accepts TCP and never answers → node-wide hang, not the apiserver. Suspect nfsop-csi-node's Bidirectional hostPath /var/lib/kubelet (mount propagation storm), PVC step new on 12.96. Collection needs a person (no node ssh): tmp/1237-collect.sh on a wait-owner --action card; master asked not to reinstall pvetest2. Then: fix on nfsop + a stormcos guard.
- **Back 11-20:** pvetest2 reinstalled before collection. Code: Bidirectional → rshared bind (rustkube-node stormpump_runtime.rs), the suspect stands. Filed stormpump#257 (kernel + PID 1 logs forwarded at runtime). New card: reproduce on pvetest3 + collect while stuck.

### 2026-11-19 — #200 (P1): the console's :9094 closed (sign-in + TLS)

- No blind window now via stormcentral#1446 (done: stormcentral signs in as install-config user `stormcentral`, viewer). Node side missing: stormpump#242 (write users/<name>.hash/.role, open) and the console seeding them (filed stormconsole#372; as admin, like admin-password). Done here: `stormcert-serving-stormconsole` (stormconsole-serving pair: node name/address + loopback) + stage check. Then: the registry lines to the master (`[kubernetes]`, `[api] user_namespace/admin_password_file/users_dir`, `tls_cert/key_file` = stormconsole-serving), health/router to https, stormdrive admin_gate enforce. **VM PASS 3cd4f74** (stage: mint exit 0, pair verifies, SANs); apiserver staged; registry lines to the master by note. Held after stormpump#242 + stormconsole#372. #802 closes with it.
- **Back 11-19:** stormconsole#372 code in 12.96 (console: 'no users … configured' until our [api] lines); stormcentral#1446 mints the viewer. stormpump#242's proof failed on pvetest2 12.96-flowsdn (reopened). #372 and #1446 wait on #200 for proofs → circle; withdrew and re-proposed c74a0fefc8c7 --after stormpump#242 only (awaiting approval; master asked).
- **Back 11-19 (later):** stormpump#242 proven (pvetest3 12.96). Turn-on = the master's stormconsole config ([kubernetes] + [api] user_namespace/admin_password_file/auth_token_file/tls; file tmp/stormconsole-component.toml); wait-owner --action card + note. The console route over https is on wip/200-console-https (must ship with the TLS console: merge, stage apiserver, ships-with stormconsole@>=new image, after the card).

### 2026-11-19 — #1050 (P0): stormblock's Volume and Replication CRDs

- Copied stormblock deploy/crds.yaml (b56852a6, already labelled) as 82-stormblock-crds.yaml: both CRDs + stormcos:stormblock-objects → kube-system/stormblock (a worker's engine uses the cluster's token for the same SA, so no extra binding). Test stormblock-objects.sh on real rustkube (engine publishes/status/lists, storage-admin grows, viewer refused, Replication, columns, no Secrets). VM; stage apiserver; `shipped` (proof api volumes ~ storm.io/name registry-data).
- **VM PASS a65ace5** (first run failed on my table check: duplicate Name, empty Node). Filed rustkube#341 (escaped-dot jsonPath), stormblock#683 (duplicate Name column). apiserver staged; `shipped`.

### 2026-11-19 — #1049 (P1): fill conditions + grow for every service volume

- The Volume object is the engine's (stormblock serves it, statfs's the mounts, does #655's resize), so conditions (VolumeFilling 80 %, VolumeFull 95 %, status.used/capacityBytes) and the grow controller (spec.grow {max, step}, whole GiB from the role's slabs, status.grown) are stormblock's. stormcos's part after: per-volume grow policy in image.toml (data goldens that accumulate: ironprom-data, registry-data, stormgit; logs don't grow) and the proof test. sc view: sc#34. **Filing the stormblock issue was refused by the session's permission check (11-19); waiting for the owner.**
- **Back 11-19:** master filed it as stormblock#690 (P1). Held after it; then image.toml grow policy + stage check + the pve proof.
- **Back 11-20:** #690 done (v24.35.0; spec.grow {max, step}; recommends the policy on the blank at compose). 82-stormblock-crds.yaml re-copied at 9f0493a3 (spec.grow, Used%); stormblock-objects.sh checks spec.grow + VolumeFilling + status.filesystem. NOT yet in image.toml: stormblock's GoldenSpec is deny_unknown_fields with no `grow` (a key would break an engine image build), and stormcentral compose doesn't apply it. Filed stormblock#691 + stormcentral#1510. **VM PASS d7e8d87**; apiserver staged 33e2f2b6eb63; held after both. **11-20:** both done (v24.36/24.37; compose refuses a grow when forge's engine < 24.37.0, which it is: 24.2.2). image.toml grow + check-image-spec check #7 are on wip/1049-grow, merge when forge's engine is upgraded (master's). Policies meant: registry-data {max 1T, step 8G}, ironprom-data {max 32G, step 2G}; fastetcd-data left to #523.

### 2026-11-19 — #1047 (P2): stormcluster-tokens may issue vm-migration

- stormcluster#118 hands a worker vm-migration's token; the coordinator's TokenRequest needs `vm-migration` in 87-stormcluster.yaml's Role resourceNames (all-or-nothing hand-over). Added; worker-tokens-rbac.sh issues it on a real rustkube. **VM PASS b31ca0a**; apiserver staged; `shipped` (proof: the Role names vm-migration); told stormcluster#118.

### 2026-11-19 — #1039 (P0): X9 blades, the fast tier

- Rule changed in thread: both halves on the HDD (stormblock /init v24.30.0, no storage: section), the SSD an empty `fast` data slab by DrivePolicy (stormdrive#157, v0.53.0+), class `stormblock-fast` (tier fast; the kubelet takes the key, rustkube-node#71, and sends it on the clone from rustkube-node#400). Done: 82-stormdrive-crds.yaml re-copied verbatim at stormdrive 14bd5e7 (v0.54.0), StorageClass stormblock-fast, tests (storage-classes, stormdrive-crds). The policy itself: the CRD needs nodes or a label; names are site data → filed stormdrive#162 (P0, scope by drives alone). Then ship the policy; proof on server8 after a wipe install.
- **VM PASS 53beb38** (storage-classes, stormdrive-crds, ONLY=rustkube-apiserver). apiserver staged. Held `--after stormdrive#162`.
- **Back 11-19:** stormdrive#162 done (e474224; an older stormdrive refuses a no-node policy, so pairing is safe). Doing: 82 re-copied at e474224, 84-drivepolicy-ssd-fast.yaml (EnsureExists), stormdrive-crds.sh applies it; VM; stage apiserver; `shipped` on server8 (fast claim on the SSD, after rustkube-node#400).
- **VM PASS 273cf8a** (stormdrive-crds applies the shipped policy; storage-classes; ONLY=rustkube-apiserver). apiserver staged cafd0b70c5dd; `shipped` (proof: on server8 drives ~ "tier":"fast").

### 2026-11-19 — #490 (P0): forge enrollment

- Both sides in 12.95 ([forge] cb1ac5f, #486 forge-enroll). Syslog: test machines claim from the old forge .202 ('hands out no forge trust'), so nothing enrolled; forge1's last install (12.95) failed. Owner's tests need forge1 on 12.95+ and a second machine claiming from it: `wait-hardware` forge1 with the pass lines; master noted.

### 2026-11-19 — #355 (P1): :5100 TLS + auth

- Clients: console ready (#104), runner push gone (stormcentral#697); kubelet (rustkube-node#167) and vmimages (#39) still http://127.0.0.1:5100; new: stormcentral perf.rs node_replicate (/v1/replicate) + /v1/goldens, /v1/media/jobs plain and anonymous off-node → filed stormcentral#1483 (suggest forge-CA client pair, SBREGISTRY_TLS_CLIENT_CA). Interim auth-only would break /v1/replicate. Held after the three; master asked for P1.

### 2026-11-19 — #682 (P3): kubelet live-migration settings

- Back in line; still blocked: stormcluster#21 (join, never run on real nodes; pair test behind stormcluster#110) gives the cluster-issued migration pair; #354 (cluster stormstorage Service) open. stormstorage#56 closed. Held `--after stormcluster#21 --after stormcos#354`; commented.
- **Back again** (the dispatcher's `--after` is met once a blocker is shipped). The pair needs no join to be known: stormcluster's ADOPTED_PAIRS makes kubelet-serving the cluster pair. Doing: kubelet `--migration-tls-cert/-key/-ca` = kubelet-serving + ca.crt, stage check, VM ONLY=rustkube-node, stage rustkube-node. URL: stormcluster#89 writes STORMSTORAGE_URL into env.d/rustkube-node. Token: file on stormstorage (a credential a remote kubelet holds).
- **VM PASS 28292a3** (ONLY=rustkube-node: the three flags, the kubelet takes --migration-tls-cert). Stage rustkube-node d6db89c9b9bc. Filed stormstorage#117 (remote kubelet credential); asked stormcluster#89 for STORMSTORAGE_URL in env.d/rustkube-node. Held `--after stormstorage#117 --after stormcluster#89`.
- **Back 11-19:** stormstorage#117 done (option B: a Kubernetes bearer, TokenReview + SAR on vmmigrations). Doing: SA kube-system/vm-migration (create/update vmmigrations only, not storage-user), minted to vm-migration.token (sno/master), kubelet --stormstorage-token-file; stormstorage added to stormcos:token-reviewer; vm-migration-rbac.sh on real rustkube; stage checks. Worker: stormcluster default service_tokens.accounts + vm-migration (file).
- **VM PASS de86e7d** (vm-migration-rbac on real rustkube: stormstorage reviews the bearer, SAR create/update yes, delete/volumes/arrays/Secrets no; stage: mint exit 0, token 0600, kubelet flags). Stages apiserver + rustkube-node requested. Filed stormcluster#118 (worker token). Left: stormcluster#118, #89 (URL), then MOBILITY test 2. **Paused for P0s #490/#1039.**

### 2026-11-19 — #64 (P?): metrics at every level, checked

- 12.95: node ironprom up on every target (pvetest1 29/29; pvetest2 all but the 3 cilium jobs, which a flowsdn node lacks). check-metrics' 6 MISSING were all loopback-only levels the off-node probe can't reach. Doing: check-metrics judges loopback/guarded levels by the node scraper's `up{job}`, network levels by flavour (cilium_host NIC or FLAVOUR), cilium controllers_failing/unreachable_nodes == 0 (stormcos-cilium#8), NIC MTU value fix (was the timestamp). Filed flowsdn#420 (no /metrics). Local run: pvetest1 0 missing, pvetest2 1 (flowsdn#420).
- **VM PASS 6816808** (from a build VM: pvetest1 0 missing; pvetest2 guarded/loopback levels ok). Filed ironprom#59 (built-in rules: target down, cilium controllers/unreachable). Held `--after` flowsdn#420; then add flowsdn's job + row and close.
- **Back 11-19:** flowsdn#420 done (f7097dc; agent /metrics on 127.0.0.1:9962, flowsdn_*; stage dca023a7d325), not yet in a release (pvetest2 12.95-flowsdn: up 0). Same target as the cilium-agent job, so kept one job (the console queries job="cilium-agent"); check-metrics' flowsdn rows: job up + flowsdn_build_info present + controllers_failing/unreachable_nodes 0. Also closes #1045. Hold `--after-install flowsdn>=f7097dc`.

### 2026-11-19 — #1021 (P2): ironprom-data for 90 days

- Measured on 12.95 (pvetest1/2, ironprom 0.4.0, 30 s): ~33k head series; ironprom_block_bytes +200 MB/day (pvetest2), +90 MB/day (pvetest1), ~2.2 B/sample. 90 d = 8–18 GB. 15d retention on 512M fills in ~2.5 days: filed ironprom#58 (retention.size), master asked for retention 2d + P1 on #58.
- **wait-owner:** A 20G blank / data_slab 36G; B small blank grown day 2 (registry-data pattern) + retention.size (recommended); C short local + central 90 d.
- **Owner 11-19: B** ("We need the ability to enlarge space"). Filed ironprom#64 (ironprom grows ironprom-data via the engine Volume object from measured rate, capped by slab room) on ironprom#58 (retention.size). Held after both; then unit env + retention 90d (master) + stage check.
- **Back 11-19:** ironprom#64 done (a98f150, f9b4425edd07; #58's guard folded in): flags --storage.volume.{engine-url,name,ca-file,token-file}; the unit already binds /data/stormcert and /run/stormblock ro, volume name ironprom-data matches. No stormcos code change; argv is the master's (ironprom's session sent it). Docs METRICS.md; `shipped` (proof get :9091/metrics ~ ironprom_volume_bytes).

### 2026-11-18 — #1019 (P0): ironprom on every node

- Registry (master's) already has ironprom: port 9091, health /-/ready, argv config /etc/ironprom/ironprom.yml (from our deploy/metrics/ironprom-node.yml), tsdb /var/lib/ironprom, retention 15d; golden-ironprom-67e48cf3f94b. Missing here: image.toml members (ironprom, ironprom-logs @system1; ironprom-data @data1, data_slab), the stormpump unit + start, the blanks, the ONLY service list. The console reads ironprom at 127.0.0.1:9091 by default (alarms need nothing).
- Size: the data slab has 559 MiB left (slab-fits). 90 days of ~10k series at 30 s ≈ 3.4 GB: does not fit. Ship ironprom-data 512M now; ask the owner separately (grow the data slab vs its own volume), and send the master a retention that fits 512M (7d) by note.
- Unit: sphealth, data /var/lib/ironprom, logs, tier-0 ro, /run/stormblock ro (engine token), host network. Stage checks; slab-fits; VM ONLY="stormpump ironprom-data ironprom-logs". Then stage those three, `shipped` with the issue's proof; the first compose needs the ironprom-data/-logs images (staged here).
- **VM PASS ccf49fb** (slab-fits 47 MiB left, image spec, unit + start + binds, blanks 512M/64M). Stages ironprom-data, ironprom-logs, stormpump requested; `shipped` (proof: ironprom-{name} pod). 90 days = #1021 (--after #1019); retention 7d suggested to the master by note.

### 2026-11-18 — #1016 (P1): DIX on mpi3mr, the hardware guide

- stormpump's loader applies modprobe.d `options` (modules.rs). Adding `options mpi3mr prot_mask=0x77 prot_guard_mask=1` to stormcos.conf. guard=1: sd picks the IP checksum when the host offers it (def 3), and the issue's proof is T10-DIF-TYPE1-CRC. Stage checks: the line (stormpump), mpi3mr in the core golden with both params (modules, modinfo). docs/HARDWARE.md (new), STORAGE.md, README. VM: ONLY="stormpump modules". Then stage stormpump, `shipped` with the console proof (needs a node with a tri-mode HBA: #187).
- Pushed 737f12a (option, checks, HARDWARE.md). First VM failed on #1018 (stage mode: initramfs log under the missing $BUILD/tmp), fixed in the next commit. **Paused 11-18 for P0 #1019**: a rerun of ONLY="stormpump modules" was in flight (tmp/sc-1016-2.log). On return: read it; if PASS, stage stormpump, `shipped` (console proof integrity T10-DIF-TYPE1-CRC), close #1018 if the pass did not.
- Rerun at 2a9fe51: #1018 fixed (initramfs built), then refused for no KERNEL= (#465; my command). On return run: KERNEL=7.3.4-300.fc45 ONLY="stormpump modules" deploy/test/stage-build.sh. Close #1018 once it passes.
- **Paused again 11-18 for P0 #1030**: KERNEL=7.3.4-300.fc45 ONLY="stormpump modules" rerun in flight (tmp/sc-1016-3.log). On return: read it; PASS → stage stormpump (and modules if its recipe moved), `shipped` (console integrity T10-DIF-TYPE1-CRC), close #1018 with the pass.
- That rerun hit my own 30-min `timeout` (rc=124) before reporting: no result. On return run it again without the wrapper (sc-build stops at the hour itself).
- **VM PASS edde46a** (KERNEL=7.3.4-300.fc45 ONLY="stormpump modules gpu misc": the line, mpi3mr in core with both params, initramfs built). Stormpump staged; #1018 closed; #1016 `shipped` (console integrity T10-DIF-TYPE1-CRC, needs a tri-mode HBA node). #1022/#1036 were my ONLY/KERNEL scoping, closed.

### 2026-11-18 — #683 (+ #1005): re-copy stormdrive's CRDs and role

- 82-stormdrive-crds.yaml from stormdrive deploy/crds.yaml at v0.51.0 (d1e1de1, the file's last change; ≥ 37b8c16 and fedea35 as #1005 asks), addon label added. 83-stormdrive.yaml: shelves and shelves/status as stormdrive's deploy/rbac.yaml. Stage check (4 CRDs, details, Drive pages/link/Link column, Shelf bays, shelves rights), storage-rbac CONTROLLERS (shelves deletable inventory), new stormdrive-crds.sh on real rustkube. Then: VM, apiserver stage, `shipped` with proof (api /apis/storage.storm.io/v1 lists shelves); stormdrive#152 follows.
- **VM PASS 5e802a4** (stormdrive-crds on real rustkube, storage-rbac, apiserver stage). Stage rustkube-apiserver e83da3a407db; #683 `shipped` (proof api /apis/storage.storm.io/v1 lists shelves); #1005 closed into it.

### 2026-11-17 — #802 (P1): the console's identity and its rights in storm-users

- stormconsole#266 is closed (v0.33.0). It names the console's rights: its ClusterRole `stormcos:stormconsole` (watches, on-demand reads, the listed writes, clusterrolebindings get/list), `stormconsole-keys` (storm-users secrets) and `stormconsole-users` (storm-users serviceaccounts get, serviceaccounts/token create), all bound to `kube-system/stormconsole`. That is stormconsole `deploy/rbac/stormconsole.yaml`, verified there by verify-users.sh (103 checks) and verify-rbac.sh.
- Doing: `89-stormconsole.yaml` in the apiserver's manifests.d (that file, less the Namespace, which 89-storm-users.yaml owns, with the Reconcile label); a `stormcert-sa-stormconsole` mint to `/data/stormcert/stormconsole.token` (the console already mounts tier-0 ro); stage checks; `deploy/test/console-users-rbac.sh` on a real rustkube: the console's sign-in path (get the account, TokenRequest for `storm-users/admin`, read and seed `admin-password`, read bindings), and refused elsewhere (other namespaces' secrets, tokens for kube-system accounts, binding roles).
- Then: the registry lines to the master by note (`[kubernetes] server/ca_file/token_file`, `[api] user_namespace/admin_password_file`), which apply with #200; stages of rustkube-apiserver; stormdrive's `admin_gate` back to `enforce` stays the master's, with #200.
- **VM PASS 75b57b9** (console-users-rbac on real rustkube: seeding, sign-in as admin and a storage-admin user, the console's 403s; storage-rbac; apiserver stage mints stormconsole.token 0600). Stage rustkube-apiserver 1863a4418e1a requested; registry lines sent by note; held `--after stormcos#200` (sign-in turns on with #200). Closes on a node: printed password signs in as admin, admin formats a drive, a storage-admin user made.

### 2026-11-16 — #1004 (P0): kernel 7.3.4-300.fc45, gpu, misc, passt, qemu

- Staged all four; none needs code. gpu and misc: golden-gpu/misc-cdc498dbf14b hold the 7.3.4-300.fc45.x86_64 split ("unchanged"). passt golden-passt-b2faffd1e156 and qemu golden-qemu-e0e5160bb1d0: "fits kernel 7.3.4-300.fc45 too: the same bytes (#1140)". `shipped` with proof console `Linux version 7.3.4-300.fc45`.

### 2026-11-16 — #1000 (P0): kernel 7.3.3-300.fc45, rebuild gpu, misc, passt, qemu

- Staged all four on the platform; none needs code. The kernel's RPMs: golden-kernel-rpms-ef7ade4e06f6 (new). gpu and misc: golden-gpu/misc-ad770d062e07 already hold the 7.3.3-300.fc45.x86_64 split ("unchanged"; their provenance names the kernel). passt (golden-passt-b2faffd1e156) and qemu (golden-qemu-831ddc7bb2b7): "unchanged ... fits kernel 7.3.3-300.fc45 too: the same bytes (#1140)". stormcentral closes #1000 when it sees the images.

### 2026-11-16 — #916 (P1): fedora-base has not staged since 11-10

- Found on the platform (stage of 1ce49ff): `FEDORA_RELEASE=45` (the platform's, Bodhi's current), and the target is 504 MiB with **32768 inodes**; dnf refused with "needs ~1700 more inodes". The VM harness (FEDORA_RELEASE=45) failed differently: `jsoncpp-1.9.6-3.fc44` is in Fedora 45, and fedora_release_only refused any other dist tag.
- Fix: refuse only a newer release; fedora-base 768M, fedora 832M (inodes); the harness checks the file count against size/16K. Then: VM (FEDORA_RELEASE=45), platform stage of fedora-base then fedora, note to the master, close #916 on a staged golden; #968's control container then lands.
- **Done.** VM PASS fa87cdd (FEDORA_RELEASE=45: 233 MiB, 5705 files). Platform stage of fedora-base: **golden-fedora-base-247cb4fee033** (Fedora 45; target 990 MiB, 64512 inodes; 232 MiB). fedora: **golden-fedora-40d40e7ae3d9** (a clone of it plus the CLIs). Release request #998. The harness floor is 40000 inodes for rpm's install-time count. #916 closed; #968 and #995 ship with these and stormpump 991ca93d58f8.

### 2026-11-16 — #995 (P0): 12.89 accepts no ssh key on first boot (pvetest3)

- Cause: 12.89 = stormpump 2999f4211b2d (new sshd unit binding control-data over /root) + fedora 2649b6529fdc cloned from the **old** fedora-base (newest fedora-base is still f77591d; my fedora-base stage left no new golden), whose sshd reads ~/.ssh/authorized_keys. The empty kept /root hid every baked key. The reporter still counted 5, because its container has no /root bind.
- Fix: control-data bound at /srv; sshd-unit binds /srv/root and /srv/maint over /root and /maint only when /etc/ssh/stormcos_authorized_keys exists. Any pairing of goldens lets the baked keys in. Then: VM stage, stage stormpump, find why fedora-base did not land and stage it again (then fedora), note to the master; proof: the ssh keys stages pass on pvetest3.
- **VM PASS d35f9a1 + 97206ec** (ssh-keys-report; the stormpump stage: no spec mount over /root, sshd-unit checks the golden first). stormpump stage 991ca93d58f8 requested; `shipped` with the sshd-unit log line as proof (its install must pass the ssh keys gate to be checked at all).
- Why no new fedora-base: every platform stage has failed since 11-10 (#916). The platform passes `FEDORA_RELEASE=45` (Bodhi's current), and dnf runs the 384M golden out of inodes ("needs 1687 more inodes"). The VM harness uses a directory, so it never sees the inode limit. #916 next (P1): the #968 golden cannot land without it.

### 2026-11-15 — #968 (P1): maint container replaces the fedora golden as the ssh landing

- Read: the master's contract (packages, host /dev /sys /proc + module tree, caps, sc/stormblock/stormdrive/sbregistry, vendored sas3flash/storcli/mlxfwmanager by sha256 + source URL, /root + /maint on kept data, size under half of fedora). Its one open question is the editions. Found: no test/appliance/production edition exists (EDITION = pod network, FORMFACTOR = server/laptop), and 20-fedora ships in every image. **Waiting on the owner** (question posted, wait-owner): (1) every release in place of 20-fedora (recommended), (2) add the edition axis first, or (3) hold. Nothing built yet.
- Plan once answered: a `maint` golden from FEDORA-style dnf5 --installroot with the explicit list, then remove dnf5/rpm db/docs/locales, measure and print the size; vendored tools fetched by pinned URL + sha256 into golden_source; a boot.d unit replacing 20-fedora (sshd, keys #521, binds /dev /sys /proc, /lib/modules from the modules golden, host net+pid, /root + /maint on the kept data volume); tlshd + console login keep working (check whether they need their own small golden); stage checks for each Done-when line that can run on a VM; the ssh-keys and console tests.
- Watch: Broadcom storcli/sas3flash and Mellanox MFT are vendor binaries under vendor licences. Check redistribution before vendoring, and file a compliance-operations issue if it is unclear.
- **Answered (owner via master, 2026-11-16): option 1, named the control container.** Doing, in this order:
  1. Keep the golden names `fedora-base`/`fedora`: stormcentral's stage inputs, gate, consistency and daily refresh are keyed by them (src/gate.rs, consistency.rs, goldens.rs). The recipe, units and docs call it the control container. A rename is its own stormcentral issue, if wanted.
  2. fedora-base: the contract's package list (no dnf5, + glibc-minimal-langpack), tsflags=nodocs, docs/man/info/locales stripped (licences kept), a check that no dnf/yum/microdnf is in the tree, and the size printed.
  3. The ssh landing (boot.d `sshd` spec): share pid; host /dev; the module tree at /usr/lib/modules ro; node and pod logs, tier-0 ro; /root and /maint from the new kept `control-data` blank (4G, data slab, `optional`, so a release without it still lets you in).
  4. Keys from absolute paths: baked keys in /etc/ssh/stormcos_authorized_keys plus install-config's. A kept /root must not add unreported keys. The reporter reads the new path and falls back to the old one.
  5. sc.sh: rewrites ~/.sc/config.toml when it is ours (marker line) and the token changed, because /root is now kept.
  6. Vendor tools: Mellanox is covered by Fedora's mstflint (`mstfwmanager`, `mstconfig`, `mstfwreset`). Broadcom sas3flash/storcli **not shipped**: the P16 zip has no licence at all, so redistribution is unknown. Filed compliance-operations#252, follow-up held after it.
  7. Stage checks + a VM stage of fedora-base and stormpump; baseline size of the old fedora-base measured on the VM.
  **VM PASS 0dae040** (ONLY="fedora-base stormpump control-data"): every tool is present, no dnf, docs or translations, python3 runs in its own root, the sshd unit's binds and the devpts mount are in place, control-data has /root 0700 and /maint, mounts has `?control-data`. Baseline: the old fedora-base is **326 MiB**; the new one is **226 MiB**, against a target of under 163. Where it goes: python3 ~30, mstflint ~45 (31 of it register databases), systemd + glib2 ~25 from ktls-utils, hwdata ~11. **Owner question posted (size).** Stages are held until it is answered.
  **Answered (master, 2026-11-16):** accept 226 MiB, cut nothing the contract names, keep the 240 guard, and print the five largest packages at every build (done). The 12.88 compose from scratch failed on `control-data` having no image; the master staged it by hand. Lesson: a new release member comes with its first stage requested in the same change. Next: stage fedora-base, fedora and stormpump, then `shipped` with a proof from the node; tlshd's own golden is a follow-up issue.
  **VM PASS after the metalink fix**: 226 MiB, the five largest packages printed, every check green. Today's lagging mirrors ("All mirrors were tried", four stages in a row) are fixed by passing Fedora's metalink as well (fedora_repo_args). Stages requested: fedora-base 42e3f6109a99, fedora bfac3a233716, stormpump 2999f4211b2d, control-data 0e43dd3955d6; the master has a note. Filed #994 (P3), tlshd on its own golden. `shipped` with proof: the ssh-keys ConfigMap shows sshd reading /etc/ssh/stormcos_authorized_keys, which only the control container's sshd config does.

### 2026-11-14 — #960 (P1): ship stormport + NetworkPort (stormpump#236)

- stormpump main has PID 1's ports.json/ports.d, `stormport` (workspace member), deploy/crds.yaml + rbac.yaml. Doing: /usr/lib/stormport root in the stormpump golden + 62-stormport unit (ro run, rw ports.d, tier-0 ro, 127.0.0.1:9112: loopback, #81), CRD + role copies, sa-token mint, ironprom job, check-metrics/METRICS rows; stage checks (unit binds, binary from its root serves series, token, manifests) + stormport-rbac.sh on real rustkube. VM: ONLY="stormpump rustkube-apiserver" + stormport-rbac + user-words. Then stages stormpump + apiserver, `shipped` (proof: np listed); close on forge1 (np list, spec.fec rs → UP, series).
  **VM PASS a16ed3a** (stage: unit binds, shipped binary from its root serves /healthz + series, token, manifests; stormport-rbac on real rustkube) + a2fdbbb (stormcentral:checks list networkports). Stages stormpump bf985759b898, apiserver ae6082ab1243; `shipped` (proof api networkports kind NetworkPort). Closes itself on the proof; forge1 spec.fec live = #959 (+ stormpump#235).

### 2026-11-14 — #959 (P1): NIC settings, state and counters at runtime

- Owner: card settings + stats/counters for all cards, UI + graphs over ironprom (cadvisor's store), no preboot tool. Model = stormdrive's Drive (CRD in the component's repo, copied verbatim here). Filed stormpump#236 (NetworkPort CRD + controller + per-port metrics; after #235), stormconsole#336 (Network page + metrics panel), stormcentral#1397 (testhost nic + verdict lines). docs/NIC.md = who does what. #959 --after stormpump#236; priorities asked of the master.
- **11-19 back:** stormcos half shipped as #960 (CRD, 62-stormport, token, RBAC, ironprom, checks list). Left: copy the console's networkports rule when stormconsole#336 adds it to its deploy/rbac/stormconsole.yaml (asked there). forge1 live check needs stormpump#235 too. Held `--after` stormconsole#336; master asked for P1 on #336/#235.
- **Back 11-19:** stormconsole#336 closed (a915fb0): its role adds `network.storm.io networkports get/list/watch`, nothing else. Copied into 89-stormconsole.yaml; console-users-rbac.sh SAR: get/list/watch yes, patch/update/create/delete no. VM: SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd console-users-rbac.sh + ONLY=rustkube-apiserver stage. Then stage apiserver, `shipped` (forge1 live check: FEC rs from the page).
- **VM PASS a782ab6** (console-users-rbac networkports SAR; ONLY=rustkube-apiserver). Stage apiserver d3e384a1ba47; `shipped` (proof: clusterrole stormcos:stormconsole ~ networkports). forge1 live = stormpump#235.
  On return: copy stormpump's CRD, RBAC (controller; console read + patch spec; stormcentral:checks read), token + unit if not PID 1, ironprom job + check-metrics row, stage checks (real rustkube keeps spec/status); VM ONLY=rustkube-apiserver (+ stormpump); stages; then close on forge1: spec.fec rs from the console → UP, no reboot, series in ironprom (needs #336, #1397 too).

### 2026-11-13 — #958 (P1): FEC fixed at runtime + one speed→FEC setting

- **11-14 owner: A** (OS owns the host port; widened into #959), rule 25G → RS, table only an override. Filed stormpump#235 (the runtime pin + console lines + /run/stormpump/ports.json). Doing: port-fec.toml in the stormpump golden, kernel reqs ETHTOOL_NETLINK/MLX5_CORE/_EN, stage checks; VM KERNEL=<current> ONLY="modules gpu misc stormpump"; stage stormpump; #958 --after stormpump#235. Live = forge1 replug x2.
  **VM PASS 018ab49** (40 kernel options, port-fec 25000 -> rs, mlx5_core core, user-words); stormpump stage 298ceecc650c; #958 --after stormpump#235 (P1 asked of the master); flowsdn#409 told (report + re-join only). On return: forge1 console, replug x2, RS + UP, close.

- Owner chose (flowsdn#409 B): one stormcos table, written into stormboot.conf and flowsdn's config; the OS fixes a cable plugged after boot. Found: forge1 (the done-when machine) is a **cilium** node, so flowsdn#409's monitor never runs there; host ports and the console are stormpump's (flowsdn#408's finding); stormbootx already reads `fec_pin = auto` + `fec_table.<speed>` (#203). Asked on #958: A stormpump fixes FEC in every flavour (rec.) / B flowsdn + forge1 reinstalled flowsdn / C both. wait-owner. Nothing built.
  After the answer (either way): image.toml `[network] fec_by_speed` → `/etc/stormcos/fec-by-speed.toml` in the stormpump golden + stage check; kernel requirement ETHTOOL_NETLINK and mlx5_core in the core modules; file the media writer (stormboot.conf `fec_pin = auto` + `fec_table.<speed>`), the fixer (stormpump under A, flowsdn#409 under B) and flowsdn's reader; #958 --after them; live = forge1 replugs.

### 2026-11-13 — #458 (P0): API health — stormcos's part live; services' rows elsewhere

- stormd#69 + #525 closed. 12.78.14 on pvetest1/2/3: console snapshot source=summary (health.json), 8 APIs healthy (PID 1 engine + registry; kubelet; stormcert's apiserver/cm/scheduler/fastetcd/stormcert). No service rows: each service's own declaration is open (cadvisor#25, minismbd#22, stormcluster#56, stormconsole#150, stormdrive#91, stormimds#22, stormipmi#90, stormlb#32, stormrdp#41, stormstorage#82, stormupdate#21, stormvm#90, vco#49; P2/P3). Nothing in stormcos. #458 --after all 13; master asked to raise them or let #458 close. On return: snapshot on a node shows service rows, close.

### 2026-11-11 — #666 (P1): aarch64 kernel goldens — closed

- stormcentral#1153 closed 11-12 (f0cab225, 74fbb9ff): `component stage modules --arch aarch64` ran this recipe with GOLDEN_ARCH=aarch64 and sealed golden-{kernel-rpms,modules,gpu,misc}-09971dc84255 (7.2.15-200.fc44, beside the x86_64 set; seen in `component images`); `component initramfs --arch aarch64` sealed blob-f5d91ab282a5d3a8 + vmlinuz blob-c7eb3b40209f1b63 from that modules golden (stormblock#514's script, every ELF aarch64). Registry lists no `arches` for kernel-rpms yet (master's, for the kernel-bump restage): noted to the master. Board = stormbootx#172, umbrella #665. **Closed 11-11.**

### 2026-11-10 — #227 (P3): sectionsystems' node unit on every node

- 9103 clash gone: stormlb#30 moved its API to 127.0.0.1:9109 (e8dee08, golden-stormlb-2d03e5032e58; metrics auto:9111). stormcluster still dials 9103 by default = stormcluster#110 (open): stormlb's own pairing, not this unit's. New: stormfn's code listens 0.0.0.0:9109 (stormfn README; not a service yet) = next clash, to file on stormlb.
- Registry sectionsystems: kind service, port 9103, config set, **goldens [] placement []** → a required member would not compose (#647's lesson). So: branch wip/227-sectionsystems (members sectionsystems/-data/-logs, unit as sketched + /etc/stormcert ro for engine.ca_file (sectionsystems#12), `start sectionsystems` on every profile, preflight/ABSENT/blanks loops, stand-in service_golden, harness source, stage check, @@SHIPS_WITH stormpump stormlb@>=golden-stormlb-2d03e5032e58); VM stage ONLY=stormpump + slab/cmdline fits. Then wait-owner --action: registry goldens/placement/wait_for_files + build; on return merge, stage stormpump, `shipped`.
  **VM PASS e702849** on the branch (ONLY=stormpump: unit + start line + pairing check, 37 start lines all carried; slab-fits, cmdline-fits 169 B, user-words). Filed stormlb#34 (its new 9109 = stormfn's default). wait-owner --action (registry). On return: stormcluster#110 must be in a golden too (new stormlb + old stormcluster = no API VIP), else --after it; then merge, add `stormcluster@>=<that golden>` to the SHIPS_WITH, stage stormpump, `shipped` (proof: log 'sectionsystems' pass / pod running). #647's branch then needs sectionsystems' -logs too.

### 2026-11-10 — #933 (P?): stormoptions' role lacks the stormblock-csi entry's kinds (stormcos-options#16)

- Read stormcos-options d6ad96b src/manifest.rs KINDS (+ DaemonSet, CSIDriver, StorageClass, MutatingWebhookConfiguration, VolumeSnapshotClass) and reconcile.rs (get_opt + server-side apply; only delete = its own namespace). Doing: get/create/patch on those 5 in 98-stormoptions.yaml; stormoptions-rbac.sh's kind list = KINDS (17), and the csi objects made as stormoptions (snapshot CRDs applied first); VM + ONLY=rustkube-apiserver; apiserver stage (same as #935's: request one after). Live = no 'not allowed to get daemonsets' in stormoptions' log; stormcos-options#16 medium.
  **VM PASS a64e6b3** (stormoptions-rbac on real rustkube: 17 kinds get/create/patch, stormblock-csi's DaemonSet/CSIDriver/StorageClass/VolumeSnapshotClass/MutatingWebhookConfiguration made + read back as stormoptions; storage-rbac, user-words, ONLY=rustkube-apiserver). Stage 055a957b6de1 requested (carries #935 too); `shipped`.

### 2026-11-10 — #54 (P3): metadata identity for host-network pods — closed

- Every piece elsewhere (rustkube#182, rustkube-node#119/#122/#342, stormimds#12, our #330). stormimds#19 closed 11-10: `stormcentral test run stormimds node` on pvetest1 12.78.1 (e58b870236) and pvetest2 12.78.1-flowsdn (dc5cc038e5), 3/0/0 each: a host-network pod's own SA token → its own instance-id/storm.pod; no token → 404. Nothing in stormcos changed. Real-VMI half = stormimds#24. **Closed 11-10.**

### 2026-11-10 — #935 (P1): stormoptions' `bind` on the wrong resource (blocks nextnfs-operator#17)

- The escalation check wants `bind` on the referenced (cluster)role, not on the binding: every catalog ClusterRoleBinding is 403 (nextnfs shared run on pvetest2). Doing: move `bind` to the clusterroles/roles rule; stormoptions-rbac.sh applies, as stormoptions, a ClusterRole + Role with a rule it does not hold and a binding to each (MANIFEST= override for a negative control on the old rules); VM + ONLY=rustkube-apiserver; apiserver stage; `shipped`.
  **VM PASS 8a7d534** (stormoptions-rbac: ClusterRole/Role with rules it does not hold + both bindings, 201 as stormoptions; storage-rbac, user-words, ONLY=rustkube-apiserver); negative control with the old rules = the issue's 403 on ClusterRoleBinding nfsop. Stage 7a04608d9411 requested; `shipped` (proof: role has bind on clusterroles/roles). Live = nextnfs-operator#17's shared run.

### 2026-11-10 — #930 (P3): CLOUDHV.fd in the cloud-hypervisor golden (stormvm#1)

- Pinned edk2 ch-1e1b96f126 (commit 1e1b96f1264a, CLOUDHV.fd sha256 9fb511fc…, from GitHub's asset digest) = cloud-hypervisor v53.0's scripts/test-util.sh OVMF_FW_TAG. Member script fetches both, PROVENANCE 2 lines, golden key covers the fd, stage check (sha + provenance). **Closed 11-10:** VM PASS (fd sha + provenance line); stage requested. Live = stormvm#1 display-vm-running.

### 2026-11-10 — #922: carry irondirectory + dirop (irondirectory-operator#1)

- image.toml members + slab + carried (as nextnfs/nfsop), stage loop, OPTIONS.md. Registry: irondirectory has no placement (master: irondirectory@system1); dirop placed, first golden requested (ecf417b5aab3). VM PASS; stormpump stage 2bdf8d616167; wait-owner --action (irondirectory placement). On return: `shipped` (proof: Option irondirectory not Unavailable). Done-when's live run = irondirectory-operator#1 short.

### 2026-11-10 — #647 (P2): (B) one node-logs volume

- Built + VM PASS on branch `wip/647-node-logs` (1eea1a9, 650c456): image.toml 19 -logs → node-logs:/l, node-logs blank (16 dirs from the units' /logs/<svc>), add-component.py, check-boot-starts, cmdline-fits, stage check, docs. Reverted on main (b5c7532, 881f45a): a required member with no golden would not compose, and a stormpump staged from main meanwhile would bind directories of a volume no release has. Main keeps only the node-logs recipe (a1e025a, missing `fi` fixed cf36d64).
  wait-owner --action: master registers node-logs (special, stormcos, node-logs@system1), drops 19 <svc>-logs from goldens/placement/logs_size, stages node-logs. On return: merge the branch, @@SHIPS_WITH stormpump node-logs@>=<golden>, stage stormpump, measure `N volume(s) mounted` on pvetest1 + an X9.

### 2026-11-10 — #881 (P?): minismbd presents the boot-helper goldens (stormipmi#41) — owner chose (B)

- **11-14:** owner's answer re-read (edited 11-12): **carry** stormbootx/-rustnic/-arm64 in every release, **fetch** baremetalservices(-maint) on demand, nic-drivers neither. On-demand half done (stormd#73 closed, stormipmi v0.8.0 = #103; its [minismbd] registry block = master's). Carry half: compose keeps boothelpers out of pallets (set_boothelpers, boothelper.is_none filters) → filed stormcentral#1398 (boothelper_carried flag, system1, row carried + node volume) and stormipmi#106 (present the carried volume, no forge). #881 --after both. On return: bind the release manifest into stormipmi's unit if #106 asks; node check :9097/api/v1/minismbd (3 carried + 2 fetched at /goldens/golden-…); close.

- **11-12:** owner (via the master): (B), every boot helper fetched on demand; nic-drivers left out (retired on stormbootx). stormd's PUT only swaps a configured golden and restarts the process, so filed stormd#73 (runtime add/remove, no restart) and stormipmi#103 (fetch from forge via the registry peer, attach through minismbd's stormd, then entries). Nothing to build here: minismbd's unit already has sbrun ro + host net for stormd's [goldens] defaults. #881 --after both; priorities asked of the master. On return: on a node, minismbd presents an added golden at /goldens/<name> (stage check if the root clone can't take /goldens); master gets stormipmi minismbd.goldenDir = "/goldens"; close.

- Found: boothelper rows (stormbootx iso, nic-drivers tree, stormbootx-rustnic, baremetalservices iso+img, stormbootx-arm64) are media/tree with no placement: on no node; names change per build, so no static [[process.golden]] in minismbd's service golden. Asked: (A) carry in every release / (B) stormipmi pulls from forge on demand + stormd golden PUT + minismbd entries (rec.) / (C) forge-only share. wait-owner. Nothing built.

### 2026-11-10 — #914 (P3): RoCE on the X9 ConnectX-3 (rocketsmbd#19, nextnfs#110)

- **Paused 11-10 for P0 #904.** Pushed (softdep, kernel-requirements, stage check). VM KERNEL=7.3.3-200.fc44 ONLY="modules gpu misc stormpump" was running (tmp/sc914.log): on return read it (CIFS_SMB_DIRECT=y on fc44 is the unverified one), then stage stormpump + modules, comment, `shipped`/hold. Filed rustkube-node#348, stormcentral#1330.
- **11-10 later:** CIFS_SMB_DIRECT unset in fc44 → requirement dropped (7882c46); VM PASS (37 options, RoCE verbs in core, softdep); stages modules 0818ddcdd110, stormpump da965abb7342. #914 --after #211, rkn#348, sc#1330. SMB Direct client finding for rocketsmbd#19 on #914.
- Here: softdep mlx4_core post: mlx4_en mlx4_ib ib_uverbs rdma_ucm; kernel-requirements (INFINIBAND, USER_ACCESS, ADDR_TRANS, MLX4_INFINIBAND, CIFS_SMB_DIRECT=y); stage check (verbs modules in the core). Doing: VM KERNEL=7.3.3-200.fc44 ONLY="modules gpu misc stormpump". Then file: rustkube-node (/dev/infiniband + memlock for a pod that asks), stormcentral (machine capability roce:mlx4_0); test images' rdma-core = rocketsmbd/nextnfs. Live = an X9 on stormcos with `rdma link` ACTIVE (after #211).

### 2026-11-10 — #685 (P0?): stage build failures: fedora-base fc45 + inodes; irondirectory F44 box vs fips-base 43

- fedora-base: the platform stage installed fc45 under --releasever 43 (--use-host-config took the box's repo files) and ran out of inodes; build VMs today resolve 43 fine (diagnostic run). Fix: own repos (fedora + updates metalinks, release key), fedora_release_only guard. irondirectory: box is F44, fips-base 43 → FEDORA_RELEASE 44 (kernel/qemu/passt already fc44). **Closed 11-10:** VM PASS (fedora-base fc44 only, fips-base openssl 3.5.9 fips.so, irondirectory 4 daemons + golden-e2e); stages 35e37e2385a9 / 3edb59c45a64 / 1ac5b7c0fae2 / e90b4e37e7e3. #915 = my ONLY.

### 2026-11-10 — #907 (P0): kernel → 7.3.3-200.fc44: passt, qemu

- Same fc44; neither recipe reads KERNEL (build VM's signed Fedora packages; qemu = QEMU_MODULES); the wave restages them (as #767). New minor 7.3, so also KERNEL=7.3.3-200.fc44 ONLY=modules (kernel-requirements). **Closed 11-10:** VM PASS (KERNEL=7.3.3-200.fc44 ONLY="qemu passt modules gpu misc": qemu 10.2.2-1.fc44 85 signed, passt own loader, 33/33 kernel options, 3311/14/1464 modules). #908 = my ONLY, closed itself.

### 2026-11-10 — #904 (P0?): 12.74.6-flowsdn install never reported 'disk laid'

- **Closed 11-10:** 4 flowsdn installs since passed (pvetest2 ×3, pvetest1), 0 short reads/unmoved/max-restarts; 12.77 carries stormblock 070ca74 (has 96802672). Gate fix 775f35de6b0c in no release yet (12.74.9-flowsdn + 12.77 = apiserver 5a105a80398f, 11-07); master asked to pick the newest apiserver.
- **11-10 later:** stormblock#574 closed (v24.1.0 96802672: initiator checks CID/offset/length, reconnect + retry; flow-over retries unmoved extents; install reports `failed`). #904 --after-release stormblock>=96802672 (CLI here lacks --after-install); master asked for a flowsdn pvetest2 install of it. On return: that install's console (flow-over complete, nothing left; reported; apiserver-listening never stopped), close.
- Not the apiserver: it answered at 15:06 (boot-ok "the apiserver answers"; pods.log shows it serving until 15:36). Cause: the flow-over's one short NVMe/TCP read (wanted 1048576, got 4096) from the appliance, never retried → "Local boot: /dev/sda is left unbootable — 1 extent(s) did not move" → no install report → 1800 s. Filed stormblock#574 (retry, reconnect, re-run unmoved extents, report a failure). 12.74.6 cilium passed: one read, not the flavour.
  The issue's "apiserver-listening exits ×10" = stormd's sleep capped at 60 s (stormd#67): a restart a minute, stopped at 10. Fix here: restart_window_secs = 30 + stage check; **VM PASS 12a73ee**; apiserver stage 775f35de6b0c. #904 --after stormblock#574 (P0 asked); then a flowsdn install on pvetest2 = the proof.

### 2026-11-10 — #902 (P1): install-time storage layout (owner 11-10, via the master)

- Contract docs/STORAGE-LAYOUT.md: per drive ESP + boot pallets + system region (mirror:N, stormblock) + data region (one stormraid set, p=1); install-config `storage:` (drives, format, system_mirror, system_size, data_raid); 8 steps. Filed storminstall#30, stormblock#573, stormdrive#136, stormraid#72, stormuefi#74, stormconsole#328, stormcentral#1318; P1 asked of the master; #902 --after them. Done when forge1 boots each drive and degraded.

### 2026-11-07 — #377 (P2): CoreDNS liveness + readiness

- stormcoredns#6 closed (395e2a4, 10-07: /health 200 across reloads); 12.75 carries golden-coredns-fce7aecdebe1 (staged after it). Doing: upstream probes in 80-coredns.yaml, SHIPS_WITH rustkube-apiserver coredns >= fce7aecdebe1, stage check, coredns-probes.sh (real binary + shipped Corefile + real rustkube). **VM PASS 9826279** (ready once synced + answering, /health 200 across a reload; /ready 200 with no apiserver = stormcoredns#33, reported); apiserver stage 5ba44a907cec; `shipped` (proof: pod has /health probe). #897 = dup; its close was refused here (not handed), left for the owner.

### 2026-11-07 — #877 (P1): stormfw on the node (stormcos#558, stormfw#1 at c54e8c3)

- Part 1 (now, inert): 95-stormfw-crd.yaml (verbatim + label), 95-stormfw-default.yaml (audit, EnsureExists, no admin CIDR), 95-stormfw.yaml (SA + role from its controller's calls), stormfw.token mint. **VM PASS da8bcc8** (stormfw-rbac on real rustkube, storage-rbac, user-words, ONLY=rustkube-apiserver); stage build 2abb9c04da7a.
  Filed: stormfw#3, flowsdn#402; question on #877 (Cilium audit, rec. B); wait-owner. Was: stormfw (deploy/build-golden.sh for a `tree` golden: static bin + /opt/stormfw/bpf/stormfw-boot; registry kind tree = master's), stormcos-cilium (enable-host-firewall + policy-audit-mode: cluster-wide audit also stops pod NetworkPolicies = owner question), flowsdn (kubernetes.host-firewall: audit).
  **11-10 decided (B)** (master for the owner): no Cilium host firewall during audit; Cilium enable-host-firewall (no audit mode) only in the enforce release, filed then on stormcos-cilium. stormfw#3 (tree: usr/sbin/stormfw + opt/stormfw/bpf/stormfw-boot, tokenFile re-read, --mgmt-cidr) and flowsdn#402 closed. No registry entry/golden yet → wait-owner --action (component add stormfw --kind tree, build).
  Part 2 (after the golden): member + optional mount, boot.d host task (CAP_BPF, NET_ADMIN, host net) with wrapper computing STORMFW_NODE_CIDR from the uplink, pod CIDR per flavour, kubeconfig (127.0.0.1:6443, ca.crt, tokenFile stormfw.token), stage check; live = hfp default READY true + the backend policy.
  Finding for enforce: default policy lets 9090/5100 from nodes only, but stormcentral/forge reach node engines and push test images to :5100 from outside; tell stormfw.

### 2026-11-07 — #143 (P1): cadvisor TLS + review auth (owner A; cadvisor#27 done, b837b78)

- cadvisor b837b78: --tls-cert-file/--tls-key-file --auth-mode review --kube-apiserver/--kube-ca-file/--kube-token-file; refuses to start on missing files; /healthz anonymous; scrapers need get nodes/metrics. rustkube apiserver has --cadvisor-scheme/-ca-file/-token-file (http default).
  Step 1 (now, inert): mints stormcert-serving-cadvisor + sa tokens cadvisor, cadvisor-scraper (the apiserver's), 96-cadvisor.yaml (SA cadvisor → auth-delegator rules; nodes/metrics get → ironprom, cadvisor-scraper), real-rustkube test, stage check; VM ONLY=rustkube-apiserver; stage.
  **Step 1 VM PASS 3c417b2** (cadvisor-rbac on real rustkube, 3 mints exit 0, pair verifies; storage-rbac, user-words); stage d610ed0ae07c requested.
  Step 2 built behind CADVISOR_TLS (off): apiserver flags + route; **VM PASS 05760ff** both ways (#883/#878 = my checks, closed). Registry argv line with the master (wait-owner --action); on its cadvisor golden G: default 1 + @@SHIPS_WITH rustkube-apiserver cadvisor@>=G + ironprom job https, one commit.
  Step 2 (one release, master's registry argv + health_scheme https + wait_for_files): apiserver --cadvisor-scheme https + ca + token, ironprom cadvisor job https + ironprom.token, 85-routes cadvisor back (backend-protocol https). Live: anon 401, unbound SA 403, ironprom + kubectl top.

### 2026-11-07 — #638 (P2): stormgit as an option — the role

- stormcos-options#15 closed (catalog stormgit, first-run Secrets; image d5ee21c71b3c). Found: stormcos:stormoptions has no persistentvolumeclaims, so stormgit's claim would 403 (option Failed). Doing: PVC get/create/patch, stormoptions-rbac.sh (every kind its README applies; stormgit's objects as the SA; no claim delete), docs. **VM PASS c6c1a13** (stormoptions-rbac on real rustkube, storage-rbac, user-words, ONLY=rustkube-apiserver); stage 14f6d6df1712 requested; `shipped` (proof: Option stormgit carried, not Unavailable). Live: enable stormgit, pod + PVC, /healthz.

### 2026-11-07 — #241 (P2): no shared engine token — the last pieces

- stormblock#382 + vco#47 closed (vco bf09484: other nodes' engines get [kube] tokenFile, else the pod SA path; node token never leaves). Found: registry vmimages [kube] has no tokenFile (so no bearer at all: it's a stormd service), and a worker's minted vmimages.token isn't the cluster's. **VM PASS 5362d80** (87 tokens Role + vmimages; worker-tokens-rbac on real rustkube: issued, reviewed, storage-user, destroy refused; storage-rbac, user-words, ONLY=rustkube-apiserver); stage 927bb3668d53 requested; registry lines noted to the master, wait-owner --action. Master's: vmimages [kube] tokenFile = "/data/stormcert/vmimages.token" + wait_for_files, stormcluster [service_tokens] accounts += vmimages, goldens. Live = a cross-node placement on the pvetest pair.

### 2026-11-07 — #391 (cadvisor reads workload identities, cadvisor#3)

- cadvisor 34a152e reads /hostrun/rustkube/workloads by default; kubelet writes /run/rustkube/workloads (rkn#84). Doing: `mount hostrun /hostrun ro` in cadvisor's unit (40-services; hostrun is 30-kube's volume), stage check, METRICS row. **VM PASS 332ca62** (ONLY=stormpump stage + user-words); stage 84a946079a5b requested; `shipped`. Live: /api/v1.3/subcontainers/ shows io.kubernetes.pod.name on a /stormpump/w… container.

### 2026-11-07 — #13: network-operator not integrated (decided)

- Owner 10-09 (network-operator#30): standalone; stormcos's network = release manifests (Cilium render / flowsdn). CLUSTER.md's 6 network-operator passages brought to that; **VM PASS c0bd060** (user-words); closed. Nothing to build.

### 2026-11-07 — #856 (P1): stormraid v0.24.0 CRDs + role (stormraid#71, blocks stormraid#49)

- 94-stormraid-crds.yaml = v0.24.0 deploy/crds.yaml (3751fc6) + addon label: RaidBench, RaidSet scrubRequest/lastScrub, pi (#598). Controller role = its rbac.yaml (raidbenches read, raidbenches/status). storage-admin's `*` already covers RaidBench. Found: storage-user (vmimages) has create on `*` in the group, so could make a RaidSet/RaidBench: own issue. Doing: deploy/test/stormraid-crds.sh (real rustkube: fields kept, controller 403 on make/delete, storage-admin 201), storage-rbac, VM + ONLY=rustkube-apiserver; apiserver stage.
  **VM PASS ad3fe3a** (stormraid-crds.sh on real rustkube: scrubRequest/pi/lastScrub kept, RaidBench 201 by storage-admin, 403 for the controller and an unbound user, results kept; storage-rbac, user-words, ONLY=rustkube-apiserver). Stage 4e5488a279e4 requested; `shipped` (proof: raidbenches CRD has destroyData). #598 closed. storage-user gap = #857 (P2).

### 2026-11-07 — #191 (P0): node name from DHCP/DNS (isolated session, checkout stormcos--nodename)

- 12.64 consoles (pvetest1, forge1): "no option 12", "no PTR record", then storm-<mac>. microdns answers the PTRs (pvetest1/forge1.g16.lo, A confirmed). Cause: stormblock /init `sed 's/.*name = \(.*\)\.$/…'` needs a trailing dot; busybox 1.37 nslookup prints none (proved on a build VM). Filed stormblock#560; option 12 = microdns#14 (open, no session). Nothing in stormcos. #191 --after stormblock#560; master asked for its priority. On return: pvetest1 + forge1 on a release with the fix show `name from DNS`, Nodes pvetest1/forge1; close.
  **11-07 14:45Z:** stormblock#560 closed (v23.25.1 d4d70a79 parse; v23.26.0 72b7e06a boot-record hostname). Newest installs (pvetest1 14:26Z, pvetest2 13:36Z) predate it, still storm-00310x. #191 --after-release stormblock>=d4d70a79. On return: read /var/lib/stormcentral/bootlog/<machine>-*/console.log for the name line, Nodes pvetest1/forge1; close.
  **11-07 15:15Z:** 12.74 initramfs = stormblock a4dabc6 (before the fix); 12.75 = 72b7e06 (has it), not installed anywhere yet. Master asked for a pvetest1 12.75 install; #191 wait-owner --until pvetest1 boots 12.75+. On return: same console check, close.
  **Closed 11-19:** pvetest1 12.95 (bootlog pvetest1-1795052287): `name from DNS: pvetest1 (192.168.31.172, confirmed)`, Node `pvetest1`. forge1 12.96 (forge1-1795115304): boots from e8:eb:d3:94:a2:81, whose reservation and PTR are `forge1-p2`, so it is named forge1-p2 (its own DNS name, as designed); renaming it is a reservation change, master's (noted). Option 12 still = microdns#14.

### 2026-11-07 — #191 (P0): node name from DHCP/DNS — cause found

- Boot logs: no option 12 (microdns#14), and the initramfs says no PTR though stormbootx names the node from reverse DNS. DNS answers fine (raw query). BusyBox v1.37.0 prints `name = x.g16.lo` without a trailing dot (od -c on a build VM); stormblock's sed needs one, its test stub prints one. Filed stormblock#559 (P0 asked); #191 --after it. Close on a release: pvetest1/forge1 named so.

### 2026-11-07 — #47 (P2): joining nodes — join shown, master reboot not

- stormcentral#360's passes (objects, VIP, worker reboot) cover the join. Left: a worker keeps the API through a master reboot via the VIP = two masters → step added to stormcentral#1272; #47 --after it. Done-when said blades; these are pve VMs (said on #47).

### 2026-11-07 — #841 (P1): stormcluster's drain moves claims (stormcluster#104, #806 test 1)

- Doing: stormcos:stormcluster PVC get/list/patch, PV get/list, storage.k8s.io csistoragecapacities get/list; 81 re-copied verbatim at stormcluster 4218823 (status.operation.progress on both kinds). Tests: worker-tokens-rbac.sh SARs (granted + no PV/PVC writes, no capacity writes), cluster-crd.sh keeps status.operation.progress; VM + ONLY=rustkube-apiserver stage. Live = stormcluster's drain-claims-understood on a release, then #806 test 1.
  **VM PASS cc4772a** (SARs + stormcluster annotates a real claim, delete 403; Cluster status.operation.progress kept, both kinds' schemas have it; storage-rbac, user-words, ONLY=rustkube-apiserver). Stage 5a105a80398f requested; `shipped`.

### 2026-11-07 — #806 (P1): mobility tests on the two-node pair (isolated session, checkout stormcos--mobility)

- Read: stormcentral#360 closed (pvetest1+2 cluster-test passes). docs/MOBILITY.md maps the 5 tests. VM live migration built (rustkube#184, rkn#40, stormvm#30), not wired: #682 (kubelet --stormstorage, token, cluster migration pair). Claims are node-local (rkn#68 decision): nothing moves a drained pod's claim or a stopped VM's disks; stormblock-csi not in any release (#820). Test 4 needs stormblock#426 (named target) + stormraid#49. Runner: stormcentral#1271 (two-node), #1161 (drain fault).
  Asked: question on #806 (A move built-in claims via stormstorage#44 mirror + rebind, drain does it, rec. / B stormblock-csi claims only); wait-owner. After the answer: file the move on its owners, a stormcos_qa mobility suite; #806 --after them + #682.
  **Master: A.** Filed rustkube-node#338 (claim move), #339 (stopped VM disks), stormstorage#106 (named placement, detached), stormcluster#104 (drain moves), stormcos_qa#84 (suite); stormblock#426 commented. #806 --after them + #682, stormblock#426, stormraid#49, stormcentral#1271, #1161; priorities asked of the master. On return: run the suite on the pvetest pair, numbers on #806, close.

### 2026-11-07 — #840 (P1): stormcluster reads DaemonSets (stormcluster#103)

- A join's WaitDaemonPods step reads apps/daemonsets (get, list); without it a 403 lets the join through unchecked. Doing: the rule in stormcos:stormcluster, SAR checks in worker-tokens-rbac.sh (real rustkube: get/list allowed, create/delete/watch-free writes refused), VM + apiserver stage.
  **VM PASS d970d59** (get/list allowed, its own list 200, create/update/patch/delete refused; storage-rbac, user-words, ONLY=rustkube-apiserver); apiserver stage requested; closed. Live = stormcluster#103's WaitDaemonPods on stormcentral#360 (no 'not checked').

### 2026-11-07 — #838 (P0): a worker's storage services on cluster-issued tokens (stormblock#557 A, stormcluster#99)

- Read: stormcluster e9d8d80 issues /data/stormcert/{stormcluster,stormdrive,stormstorage}.token + engine-cluster.json by TokenRequest at the cluster; needs `serviceaccounts/token` create, resourceNames stormblock/stormcluster/stormdrive/stormstorage, in stormcos:stormcluster. stormdrive (kube_token_file, read per call) and stormstorage ([kubernetes] token(), read per call) re-read; both bind /data/stormcert as a dir ro, so a rename shows: no restart. Engine unit unchanged; ADMIN_GATE=audit stays.
  Doing: rule in 87, deploy/test/worker-tokens-rbac.sh on a real rustkube (stormcluster gets the four, refused others; issued stormdrive/stormstorage tokens pass the engine's TokenReview + storage-admin SAR), VM + ONLY=rustkube-apiserver stage, apiserver stage. Done when = stormcentral#360's two-node test.
  **VM PASS ec92330** (worker-tokens-rbac on real rustkube: the four issued, default + other/stormdrive 403, issued tokens reviewed + storage-admin; storage-rbac, user-words, ONLY=rustkube-apiserver). #839 = my test taking only 201 (rustkube answers 200), closed itself. Stage b97ff2a5379f requested; `shipped`. Live = stormcentral#360: a worker's stormdrive format + stormstorage array call reviewed at the cluster.

### 2026-11-07 — #837 (P0): forge-trust needs settrust (stormblock#555, v23.22.3)

- Read: the engine's PUT /api/v1/forge/trust = `settrust` on forge; GET = `get` (name `trust`); PUT /api/v1/forge and DELETE stay `destroy`. stormcert only does those GET and PUT, and an ordinary `update` on forge reaches nothing it calls, so `update` leaves the role. Doing: role get + settrust, guard (settrust counts as a write, only this role names it), forge-trust-rbac.sh on a real rustkube (custom verb, SAR); VM ONLY=rustkube-apiserver; apiserver stage. Live also needs stormcert#144; #490 --after it.
  **VM PASS 2e75b1f** (forge-trust-rbac.sh on real rustkube, storage-rbac, user-words, ONLY=rustkube-apiserver); stage c73f449ee420 requested; `shipped`. #490 --after stormblock#555, stormcert#144. On return: a first boot with [forge] logs `gave the storage engine forge's CA and bootstrap token`, no refusal, then #837 and #490's owner tests.

### 2026-11-06 — #833 (P1): Cluster CRD copy stale

- Copy from stormcluster at 9037636 (spec.endpoint, spec.forge, storage fields). deploy/test/cluster-crd.sh on a real rustkube + stage check; VM ONLY=rustkube-apiserver + user-words. Then the apiserver stage.
  **VM PASS 18f96d4** (real rustkube keeps endpoint + forge, prunes an undeclared field; stage; user-words). Apiserver stage requested; `shipped`. Live = stormcentral#360 posting spec.endpoint.

### 2026-11-06 — #828 (P0): forge1 12.58.5 warm reset, no modules (isolated session, checkout stormcos--veth)

- **Cause:** not module loading. The warm reset booted kernel 7.2.15 (kernel1 v29, left by 12.61) under 12.58.5's 7.2.10 modules volume, so /lib/modules/<uname -r> does not exist: phase modules 1 ms, coldplug 0 devices (node's /api/v1/history/boots). v28 had tries=0: stormblock's rerank re-arms only pallets it copied, and boot-ok has never marked a pallet (0 marked, 182 404s across every bootlog) since mark_successful looks at drives only, not boot_disks. = stormblock#552 (+ stormuefi#70: the tie across disks, server8). pvetest1's VM is made fresh, so one pallet and no fallback.
  Done here: boot-ok refuses to mark a kernel with no modules (ERROR at start); a 404 on a pallet the engine lists is an ERROR; nft_masq + kernel requirements + stage check. VM PASS 5ef4ffb (ONLY="modules gpu misc stormpump", boot-ok 16 cases, user-words); stormpump stage requested. Analysis on #828; stormpump#217's race corrected there. #828 --after stormblock#552, stormuefi#70 (no priorities: asked of the master). Then 3 warm resets on forge1 (pvetest1 has no older pallet, so it shows nothing) and close. Expect boot-ok's listed-pallet ERROR on local boots until stormblock#552 ships.
  **11-06 later:** stormblock#552 (v23.19.2, 0d792b5) and stormuefi#70 (0.12.5) closed. 12.64 (composing 23:30Z) carries stormblock + initramfs @b501164, esp @fdec2bf, kernel 7.2.15. Doing: read pvetest1's 12.64 install for boot-ok `marked` (first real engine over boot-ok.sh); then the 3 warm resets on forge1 = master's (node's :9094/api/v1/history/boots shows kernel + modules phase per boot, readable from here).
  **12.64 on pvetest1:** reboot from disk `boot-ok: marked` (first ever, SELECTED kernel1 v32). First boot (claim) logged my 404 ERROR falsely: a network clone is listed too. Doing: only an ERROR when handover.json's slabs aren't nvme-tcp://; VM boot-ok + ONLY=stormpump, stage stormpump. Then #828 waits on the master's 3 warm resets on forge1.
  **VM PASS 3baf346** (boot-ok incl. under the golden's busybox, user-words, ONLY=stormpump); stormpump stage requested; #828 wait-hardware forge1. On return: read forge1's :9094/api/v1/history/boots (kernel = release's on each boot, `modules` phase ~3 s), close. Filed nothing new; 12.64 itself logs the false ERROR on its first boot.

### 2026-11-06 — #538 (P2): nvme-fabrics at boot

- modules-load + kernel-requirements + stage check; VM PASS 61a71d3 on 7.2.15, stormpump stage requested, `shipped`. Live = /dev/nvme-fabrics on a node.

### 2026-11-06 — #826, #820: carried, not mounted

- **Closed 11-10:** rkn#332 medium 3de88a5e17 (pvetest3, 12.74): nextnfs listed in carried, not mounted, pod Succeeded on its own clone root; on-no-list image ErrImagePull. With 12.64's 79 mounts + nothing attached at boot, all three done-when checks hold.
- rkn#294 done (cfb9471). 12.63 passed both pve (#814, #812 closed). Doing: [mounts] carried -> /etc/stormblock/carried, 5 servers moved, 7 csi images added, stage. VM PASS 080794a (79 mounts); @@SHIPS_WITH rustkube-node >= 53fe7e4a535e; stormpump stage requested. Needs: registry start=false + goldens/placement for the 7 (master); stormcos-options#16 (catalog entry); #538. #820 --after those.

### 2026-11-06 — #820 (P3): carry stormblock-csi

- Not yet: seven more boot mounts on every node, against #647. #820 --after rustkube-node#294 (run without a mount). Then members with no [mounts], a stormoptions catalog entry, #538. Failover half = #354, stormstorage#56.

### 2026-11-06 — #38 (P1): fleet lifecycle — stormcos's share nearly done

- API = cluster.storm.io CRs (stormcluster#12); #268, #278, #282, #659, #568 done here. stormcluster#21's worker join built, not on real nodes. #809 part 1 VM PASS 6d3c158, apiserver stage requested; #809 closed 11-06: no start line, fact = [cluster] role; forge off drops the NVMe target = stormblock#548 (blocks fabric on any member). #38 --after stormcentral#360. #809 part 2 (a start line for the storage role) needs: what serves. Then #38 closes on stormcentral#360's multi-node test (in an isolated session).
  **Closed 11-07:** stormcentral#360 closed on two full `testhost cluster-test` passes on pvetest1 + pvetest2 (cilium 12.70 b8a2d7f96a, flowsdn 12.71-flowsdn dc28256b39): form, join, one API, pod + claim + VM on the worker, reboot + rejoin, release to SNO, dissolve. Storage role needs no start line (#809). Left elsewhere: promote (#176), image from the seed (stormcluster#28), cilium claim 320 s (stormcos-cilium#51), movement (#806).

### 2026-11-06 — #817 (P1): release ISO size (isolated session, checkout stormcos--isosize) — done

- docs/ISO-SIZE.md, tools/isosize. Real full ISO of 12.58, both flavours: 3.22 GiB; zstd per chunk 0.96 GiB; trims to about 0.67 GiB (estimate). One-service z-stream 25.0 MiB, 9.7 MiB compressed. Blanks cost 0.1 MiB once compressed, so no new issue for them. Filed: stormdist#13 (zstd), #822 (one stormd), #823 (fedora), #824 (modules), #825 (cni-bin), stormcos-cilium#49, stormcentral#1239. `stormcentral request` is refused on this token: filed by gh, master asked for the other projects' priorities and proposals.

### 2026-11-06 — #354 (P3): Service for the cluster's stormstorage

- Waits on stormstorage#56 (who keeps the Endpoints, or a label); single node needs nothing. #354 --after it. Then one manifest + stage check. #682 waits on this.
  **11-06:** stormstorage#56 settled: selectorless Service, leader keeps Endpoints. VM PASS 7af00dd (manifest, pair, start line, real-apiserver test); stages requested; `shipped`. Left: master's [store] registry block; stormcluster#89 (env.d); stormblock-csi#63.

### 2026-11-06 — #137 (P3): catalog sources

- Forge version fine (1837 items). Left: forge's stormcentral source = stormcentral#542's root step; node peer = stormblock-registry#156 (merge the forge it found; no env line, #271's forge-url is per site). #137 --after both, then check a node's catalog and close.

### 2026-11-06 — #571 (P2): the ask for optional kernel images

- stormblock#383 + stormpump#145 built. Doing: kernel-optional task (POST /api/v1/kernel/optional per image until present/ready), engine [kernel] client_cert/key on system-data identity (#486), forge_ca = apiserver-ca.crt (forge's engine serves its node CA's cert, stormcert#136). VM PASS 02d7dd1; stages requested; #571 --after #486. Live needs enrolment (#490, #486).

### 2026-11-06 — #814 (P0): 12.62 tombstoned, no control plane — mine (#803)

- 8bec319: `/pallets` rslave on stormcert + kubelet; /pallets is a link, stormpump's #61 check never matches, EAGAIN at every start (stormpump#213; fixed there 2b3fd64, #214). Done: volumes name /p, stage guard propagation-sources.py, VM PASS cb261ab, stages requested (`shipped` once its item was handed over; golden-stormpump-d8044defe3ba). Goldens 8bec319..61bfeaf carry the bad units. If the kubelet retries errno 11: drop hostroot rslave. Lesson: stage reads text; propagation needs a node.
  #774 --after #814; master: N+1 = that release, pvetest1 on 12.61 = N.

### 2026-11-06 — #804 (P1): speed analysis (isolated session, checkout stormcos--speed)

- docs/SPEED.md + tools/speed/tables.py (tables, timeline, 18 ranked fixes, targets). Token refuses `request` on other projects, so filed by gh: stormbootx#189, stormblock#544, #545, rustkube-node#325, flowsdn#396, #397, stormcos-cilium#46, stormvm#111, stormcentral#1231, stormpump#212, here #810 (--after stormpump#212), #811. Numbers + target added to 13 open ones. Priorities, proposals and a flowsdn hardware install asked of the master by note.

### 2026-11-06 — #803 (P1): units for in-place updates (stormupdate#38)

- Doing: release rshared, /etc/stormblock ro, readers rslave (stormcluster, stormoptions, kubelet /pallets + /hostroot, stormcert /pallets), runs-from= on 7 rootless tasks, static-pod stop waits 5 s (a restart must not put the same text back before the kubelet reads the dir), CRD copy; VM ONLY=stormpump + placer test.
  **VM PASS 61bfeaf;** stages requested; `shipped`. Closes on the first in-place testhost update.
  Risks to watch on a node: stormupdate's shared_rw wants `rw` on /p and the release mount, which may be mounted ro (told on stormupdate#38); rslave on hostroot can hit stormpump's EAGAIN window at boot. Live: testhost update with a z-stream, no boot id change (master's).

### 2026-11-06 — #802 (P1): admin login — waiting on the owner

- **11-10:** storminstall#28 + stormpump#210 closed; sc#27 built to the shape (sc 66c91e9), #802 no longer waits on it (master). Left here: the console's apiserver identity + rights in storm-users = stormconsole#266's to name (asked). Circular: #266 is held after #802 → master asked to lift it; #802 wait-owner --action. Then: Role/RoleBinding + identity, real-rustkube test, registry keys, stormdrive admin_gate enforce.
- Read: console has login/argon2/roles/audit; users in a config file (stormconsole#15, needs-owner: SA in storm-users, rec. A); stormconsole#266 = console part. Asked on #802: installer mints + hash in install-config (A, rec.) vs node mints + writes to forge (B: no secure node→forge verb, no forge on ISO sites). Nothing filed or built.
  **11-06:** master: A; #15 closed into stormconsole#266. Doing: docs/ADMIN-LOGIN.md (contract, SA per user), 89-storm-users.yaml, console bind, stage check; filed storminstall#28, stormpump#210, sc#27; stormcentral#1222 told; VM PASS at 9542b44, stages requested; #802 --after storminstall#28, stormpump#210, sc#27 (stormconsole#266 and stormcentral#1222 are held after #802: master asked to lift both). Later here: console's rights in storm-users once #266 names them; registry keys; stormdrive admin_gate back to enforce.
  Was: after both answers: file storminstall, stormcentral, stormpump, sc; here: bind the hash dir into the console, storm-users ns, admin → cluster-admin, console's role there, stage check, docs. Login on a node needs #200 first (auth-on blinds stormcentral's log reads = stormcentral#807, no forge signer until #187; :9094 plain). Map on #802.

### 2026-11-06 — #320 (P2): vmimages :9099 TLS — the console's registry line is left

- Mint + grant shipped since b2bcb83ab712; no shared token (console presents stormconsole-client). stormconsole#55 done (d04adc0, keys [vmimages] ca_file/cert_file/key_file; an older console exits 78 on them). Callers of :9099 read: only the console, the test container (SA), health.
  Doing: stage check of the real client pair, SECURITY rows; VM ONLY=rustkube-apiserver. Then the registry line + console golden = master's (note, same golden as #371's [node_tls]). Then vmcloud-image-operator#16 drops allowAnonymous in or after that release and runs check-security on 9099.

### 2026-11-06 — #371 (P2): stormd APIs over TLS — stormd#71 done (golden-stormd-6aadb18d2e29); switch built, off

- **11-06:** VM PASS 51d9465 with STORMD_API_TLS=1 (stormpump + apiserver + rustkube-node stages, stormd-tls.sh first boot, user-words); stormpump stage requested for the mounts; registry line sent to the master, #371 waiting on it.
- Doing: mounts + STORMD_API_TLS switch (off) + stormd-tls.sh/stormd-units.py; VM stage with it on and off. No blind window: console needs [node_tls] in the registry (master) then a console golden G. Flip = default 1 + @@SHIPS_WITH rustkube-apiserver/-node
  stormconsole@>=G + ironprom's stormd job https + check-metrics + SECURITY rows, one commit; master flips build.stormd_api_tls in that release. (The rest of this entry is from before stormd#71.)

- Readers are ready (stormconsole#130/#49 [node_tls], stormd#59, stormcentral#670 behind build.stormd_api_tls), but stormd exit(1)s at start on a missing pair (main.rs:164) and the pair is minted under stormcert's
  stormd (:9082): first boot would deadlock, every other stormd would restart-loop. Filed stormd#71 (missing = not yet, never plain); #371 --after it. Nothing switched.
  Then, one change: tls + client_ca_file (node CA, /run/stormblock/forge/ca.crt) in stormcert.toml's and the kubelet's [api]; tier-0 at /data/stormcert + sbrun ro in every stormd unit lacking them (by a read of the units: tier-0 cadvisor,
  stormvm, minismbd; sbrun rustkube-node, cadvisor, stormlb, stormvm, stormimds, stormrdp, stormoptions, minismbd); ironprom's stormd job https + its pair (/metrics isn't open, #32), check-metrics; stage check incl. a first boot with no pair;
  stormd input golden. Master's: console [node_tls] (registry) + `settings set build.stormd_api_tls=true` + `component build-changed --force`, one release; then console require = true. Sessions lose anonymous :9085 logs (read through the console).

### 2026-11-05 — #668 (P1): flavour switch over kept data — blockers closed, one gap here

- rustkube#236/#299 and flowsdn#388 closed (goldens rustkube-apiserver-4b47213c228d, flowsdn-832069f7e33b; no release yet). Audit found my 11-03 "nothing to change in stormcos" wrong:
  75-hubble-relay (the issue's own Deployment) and 58-cilium-l2 have no mode, so they are EnsureExists and never pruned. Doing: Reconcile on both, guard deploy/test/flavour-prune.py in the
  apiserver stage, VM ONLY=rustkube-apiserver. CRDs stay (pruning deletes instances). Closes on the switch both ways on server1 (master's). server1's existing leftovers are in no inventory: how to clear them is a question.
  **11-05:** VM PASS 2a31457 (both flavours, negative control, user-words; #784/#785 = my commands, closed); apiserver stage requested. Question on #668 (A one delete, rec. / B clean data half / C rustkube prunes unrecorded); wait-owner. After the answer: --after-release rustkube-apiserver + flowsdn; the switch both ways on server1 = master's.
  **11-06:** master decided (A). Commands on #668. #668 --after-release rustkube>=847063d, flowsdn>=0072c3a (the registry has no rustkube-apiserver component); then server1 install + delete + switch both ways = master's.

### 2026-11-04 — #774 (P1): N+1 after 12.61 for stormupdate#19 — the master's compose and install

- Asks for a compose + pvetest1 kept on N: both the master's (this token can't touch releases, and installs are the master's). Nothing to change in stormcos. State 22:3xZ: pvetest1
  on the master's 12.58.1 install, 12.61 waiting (cee206a76c), not passed anywhere yet; no 12.61 member has a newer golden, so N+1 needs a new golden first. Status on #774, master told.
  Close when N+1 is composed and pvetest1 runs N (that hands #19 back to stormupdate).
  **11-06:** 12.63 passed pve (#814 closed) but is tombstoned for its console (stormconsole#284); N = 12.61, N+1 = the next good release. wait-owner --until the master says so.

### 2026-11-04 — test/performance crawl since 10-28

- 16 samples since 10-28 (pve 12.55-12.58, server1 12.54-12.58, Dell 12.58, server7 12.58 x3; tmp/crawl1104: cmp.py, ser.py, g.py). The API now needs the session
  token. pve 12.56 spikes back at 12.58 = noise. Filed: stormblock-registry#150 (by-digest forge image seals, tag 404s), stormcentral#1182 (reboot_to_all_pods reads pre-reboot status: server7
  232 s vs real ~526 s, so 232 -> 788 s is false), #1183 (Dell firmware 650 s = the reboot's banner), stormcluster#78 (short: UnknownIssuer :9102), stormrdp#43 (vm-frame rdp-1 Pending). Priorities by
  note (token 403). #664 commented (server7). Tracked: pvetest1 EMFILE = stormblock#510 (closed), test runs = #271, stormcentral#1144/#1164, stormdrive#97, stormpump#194, stormpanel#7; server1 12.58 flowsdn
  objects = #668; server7 = stormbootx#180, stormblock#528, rkn#311; server8 = stormblock#476; 12.57 update = #673; CI = ironrdp-storm#5/#9 only. Not filed (one sample, in the spread): Dell
  warm_vm_start_max 7.07 s, kubelet_node 8.4 s, boot_to_installed +23%; server1 warm probes on 12.58 ran with flowsdn pods stuck.

### 2026-11-03 — #767 (P0): kernel → 7.2.15-200.fc44: passt, qemu

- Same fc44; neither recipe reads KERNEL (build VM's signed Fedora packages; qemu = QEMU_MODULES since #651); the wave restages them
  (as #678/#695). Doing: VM stage ONLY="qemu passt"; close if PASS.
  **Closed 11-03:** VM PASS 2d33ad1 (qemu 10.2.2-1.fc44: 85 signed pkgs, fits 112M; passt 0^20261002.gcba3570-1.fc44 via own loader, 2 signed). Wave stages them.

### 2026-11-03 — #661 (P2): DEFERRED_STRUCT_PAGE_INIT — the MR is the owner's

- Owner approved (A), the kernel-ark MR from their account: Signed-off-by is their attestation and no GitLab account here, so wait-owner
  --action with the exact commands. Checked the draft first: numbers re-read from the bootlogs (Nodes=1 true); f44 config has it off; file =
  fedora/generic/x86 (new, overrides generic); dropped aarch64 (RHEL sets x86 only); "300 → 28 ms" not in e44431498f5f, so replaced by its
  1096 → 126 ms; "shipped for years" dropped. Closes when the MR is decided; then re-measure on the first kernel with it.

### 2026-11-03 — #374 (P2): engine :9090 over TLS — owner chose (A)

- **11-07, step 4, callers:** all 13 + stormbootx#183/stormcentral#1173/stormblock#524/#525 closed; stormpump#200 built (open for its live check). pvetest1's engine: tls.mode optional, serving https, :9089 listening. Done 58fe538 + b099589 (VM PASS both): PID 1 api https + ca=, registry https + CA + tier-0, kubelet --stormblock https + --stormblock-ca, stormvm STORMBLOCK_URL https, forge-trust engine-ca-file; SHIPS_WITH stormblock >= golden-stormblock-9e36b0662d66 (stormpump also registry >= ad86ad944865, stormvm >= 0c64dda8e77b). Stages 0164c86229cf / 55f547881c27 / 0ad6801cf17d. Registry lines (stormstorage, console, stormdrive, stormcluster, stormupdate, stormipmi) on #374 with the master, wait-owner --action. Left before required: boot-ok (busybox, no TLS), ironprom (#64), sectionsystems unit (#227), stormpump#201, stormbootx >= v0.36.0.
- **11-04, step 4, engine half (done):** VM PASS 4f0b9c4 (engine-tls.sh + user-words), stage build 9e36b0662d66 requested. Then #374 --after the 13 callers; on return: name that golden in @@SHIPS_WITH, move `api` + ironprom. Details on #374.
  Plan was: stormblock v23.14-16 done (#483, #525, #524). `adopt-ublk` reads /etc/stormblock/stormblock.toml by default, --api/--data-dir override it, so
  no argv change: the golden's toml gets the pair, CA, tls_mode optional, boot_listen 9089. `optional` leaves unmoved callers working, and the plain count needs it on. Test: deploy/test/engine-tls.sh
  (the golden's binary + config, as stormbuild), in the stormblock stage. Next: VM stage, golden; then the `api` line + ironprom (SHIPS_WITH that golden: an https line on a plain engine is `down`
  and the keeper follows it). Left: 13 callers open, boot-ok (busybox wget, no TLS), step 5.

- (A) = a plain boot-only listener (verbs: health, intent, both claims, command + done, installed) + TLS on :9090. Today tls_cert makes
  :9090 HTTPS only at one stroke, so callers can't move one by one: asking stormblock for plain+TLS on one port during the move, with a
  count of plain requests as the exit test. Doing: file stormblock (boot listener + initramfs; both modes), stormbootx (boot port, falls
  back to api_port), stormcentral, one issue per caller of :9090; order on #374. Here now: stormcert-serving-stormblock mint + stage
  check + SECURITY row (nothing reads it yet). Later here: engine config + boot port in the unit, then `required` at 0 plain requests.
  **11-03:** filed stormblock#524 (boot port), #525 (plain + TLS, plain count), stormbootx#183, stormcentral#1173, stormpump#200 (first-boot
  deadlock), callers rustkube-node#312, stormblock-registry#149, stormstorage#96, stormconsole#160, stormdrive#101, stormvm#110, vco#53,
  stormcluster#77, stormupdate#32, stormipmi#94, sectionsystems#12, stormblock-csi#62, stormcos_qa#81; order on #374; priorities by note.
  Mint VM PASS 7fc50b1 (ONLY=rustkube-apiserver + user-words; #768 = my check, closed itself). Golden = next wave (nothing reads the pair).
  #374 --after stormblock#524, #525, #483, stormbootx#183, stormcentral#1173, stormpump#200. Then the engine config in `optional`.

### 2026-11-03 — master: #545, #458, #523 back as P0 (in that order)

- #545 **done 11-03:** 105 unexplained kinds of 12.58 (3 installs) all explained: stormcos_qa 642d156 (25 known.toml [[line]]s,
  tested 0 left on the three unexplained.txt), filed 13 (rustkube-node#305-#307, rustkube#300-#302, stormcos-cilium#44,
  stormbootx#178, stormpump#197 P1/#198, stormblock#521, stormcentral#1167/#1168), priorities by note. Summary on #545 (tmp/545).
  Closes on two releases at 0 unexplained.
- #458: stormcert's health.d ENOENT = stormd race (record() publishes after dropping the lock, one <file>.tmp for every probe;
  3x per boot after the 5-probe burst) → filed stormd#69. #525 **done 11-03:** e0fe452 (console: sconrun /run/stormpump ro *before*
  sphealth health.d rw — binds in order; sconsys system-data ro optional), VM PASS, stormpump stage build 2429607c1ff4, `shipped`.
  #458 --after stormd#69 + #525's release.
- #523: set up the >=300 MB fastetcd DB reboot test on a pve machine. Note: Dell 12.58 kept data had a 405 MB store file at its reboot.
  Doing: deploy/test/fastetcd-large-db.sh fill|size|clean (API only; a7272e9, fix 92d11c9 after #758) + stand-in test; pve VMs
  exist only during an install, so the fill → reboot → check is an install step = stormcentral issue (draft tmp/523-sc.md).
  **11-03:** VM PASS 92d11c9; filed stormcentral#1169 (the install step + pass rule); #523 --after it. Dell 12.58 = 405 MB file opened 5.6 s, no kill (on #523).

### 2026-11-03 — #600 (P3): [fabric] peers in the engine config — waiting on the owner

- The engine config is sealed in the stormblock golden (same on every node, built before any cluster), and stormblock reads
  [fabric] peers once at start, so stormcos can't write "every other node". Asked on #600: (A) engine lists k8s Nodes itself
  (rec.; stormcos = one line + `list nodes` for the stormblock SA) / (B) stormcluster writes a peers file, stormblock peers_file
  / (C) static install-config. Either way after #374 (engine :9090 TLS, not built). wait-owner set. Nothing built.
  **Owner 11-03: A.** Filed stormblock#520 (peers_from = "kubernetes"); #600 --after stormblock#520, #374. Then: config line +
  nodes get/list/watch for kube-system/stormblock (88-storage-identities.yaml) + stage check.

### 2026-11-02 — #695 (P0): kernel → 7.2.14-200.fc44: passt

- Same fc44; the passt recipe reads no KERNEL (build VM's signed Fedora package, own loader); the wave restages it (as #658/#678).
  Doing: VM stage ONLY=passt to show it builds today; close if PASS.
  **Closed 11-02:** VM PASS 405e015 (passt 0^20261002.gcba3570-1.fc44 via own loader, 2 signed pkgs, 23 s). Wave stages it.

### 2026-11-03 — 12.58 published: the 13 in_release P0s against its installs (master)

- Read /var/lib/stormcentral/bootlog/{pvetest1-1793246528,pvetest2-1793223672,C2NR0Q2-1793722219} + the Dell console's health API.
  Closed with evidence: #554 #543 #488 #373 #369 #293. Commented, left in_release: #545 (unexplained 26/22/57 distinct), #523 (no
  300 MB DB reboot), #521 (X9, update, ConfigMap read), #470 (short's root check blocked by #271: 12.58 registry 0.51.1), #458 (no
  service rows; engine/registry = #525; stormcert health.d write ENOENT found), #456 (stormconsole#121, #525), #280 (no server8).

### 2026-11-03 — #271 (P1): the forge peer on every node

- **11-06, #805 closed:** 12.58.x has registry f855f81 and stormpump f1fc723, both before the forge peer; test machines take test images on 12.61+ only.

- Design moved (master, stormpump#146 option C): no replication.json. sbregistry finds forge itself: v0.53.0 booted-from forge
  (/run/stormblock/forge/url, stormblock-registry#145), v0.54.0 install-config's forge.url at /etc/registry/forge-url ahead of it
  (#148); stormpump f319411 writes /state/config/registry/forge-url. The registry unit already binds both (sbrun ro, regauth ro).
  Doing: unit comment, stage check (both binds, no SBREGISTRY_FORGE*/REPLICATION_FILE override), INSTALL-CONFIG row, FORGE.md;
  VM stage ONLY=stormpump + user-words. Live = a node replicating `from: forge` on a release with registry >= v0.53 (master's).
  **Done 11-03:** 82d1161 (+ docs 3fe39a9, 6c4ce55: user-words caught a CLUSTER.md 'golden', #753 closed itself); VM PASS 6c4ce55.
  Status on #271. **11-03 (own token):** `component stage stormpump` = stage build 078e4244d13f; `shipped`. Closes on a release's
  test runs fetching from forge unrefused.

### 2026-10-30 — consistency pass #5 (#65)

- 162 docs / 30 repos changed since 10-23 (nana-*, stormcentral-ui mirror, master-logs, status records excluded), 5 read-only
  audits (brief + slices + results in tmp/c65e). Then: file on the wrong repo (search first), prioritise, summary comment on #65.
  **Done 10-30:** 17 filed (4 P2: stormcos#683/#684, stormcert#130, stormfn#37; 13 P3) + 2 comments (stormfn#34, stormcentral#1153);
  summary on #65. Other projects' priorities sent to the master by `note` (token 403 outside stormcos).

### 2026-10-28 — test/performance crawl since 10-21

- 35 samples (Dell 12.37; server1 12.37–12.54; pvetest1/2 12.38–12.55; tmp/crawl1028: cmp.py, med.py, ser.py). pve: one-release spikes
  (12.39–12.42 apiserver/reboot) recovered by 12.49, 12.55 inside the spread; boot_phase_network_workloads moved (12.35+) but total
  boot fell 150 → 35 s. server1 reboot → apiserver 359 → 501 → 613 s (12.49/12.52/12.54), all after root ready = rustkube#290 (P0),
  numbers commented; stormblock#490. Installs: server1 12.40/12.52/12.54 CRDs/cilium after reboot = #626/stormblock#502, 12.49 CNI =
  rkn#293; server8 = stormblock#476/stormcentral#1065; pvetest1 updates = #604/stormupdate#27/stormcentral#1085. Test runs (all 500
  error, last 10-22 23:00Z): forge 502 = stormcentral#697/#271, stormpanel#7. CI: only ironrdp-storm; filed ironrdp-storm#9 (P3).

### 2026-10-28 — #490 (P0): forge side of enrolment — waits on stormcert#81

- [forge] mints the CA, CRDs, signs; nothing creates the bootstrap-token Secret or PUTs /api/v1/forge/trust (stormblock#381 says
  forge's stormcert does) = stormcert#81 (open, no priority; noted). After it, one change here: stormcert server config file
  ([kubernetes] SA token + [forge]), RBAC (forge-node-signer binding, storage.storm.io forge update, bootstrap Secrets), engine
  loopback, no [attestation] until #374, stage check, ENROLLMENT/SECURITY. --after stormcert#81 (token).
  **11-06 later:** stormcert#135, #137 closed, #136 built. [forge] + apiserver-ca-file set, VM PASS cb1ac5f (server stays up with no apiserver), stage requested. Needs a stormblock with #540 (v23.18.0; 12.64 has it) for apiserver-ca.crt. Live = owner's tests with #486.
  **11-06:** stormcert#81 done. 5f715fc set [forge]; its stage FAILED: main.rs ensure_crds is fatal before the CRL write, and the apiserver waits for root.crl = no first boot. Turned off at once, stage refuses it. Kept: 84-forge-signer.yaml, stormcert-forge token, HOSTNAME env. Also found: the ca handed to nodes (forge signer) doesn't sign forge's apiserver (node CA), so forge-enroll sends nothing; seed takes a self-written ca.crt over the kept forge CA. Filed stormcert#135, #136, #137; #490 --after them. VM PASS 9eea911.

### 2026-10-28 — #486 (P0): node enrolment client (stormcert-agent forge-enroll)

- Blockers closed (stormcert#79 verified on real rustkube, stormblock#381, rustkube#264). Wiring gap: forge-enroll takes
  --forge-url as a value, but the node has /run/stormblock/forge/url as a file, the apiserver golden has no shell, and with no
  forge dir / no system-data it would exit and restart for ever → filing stormcert (--forge-dir: read url/ca.crt/bootstrap.token,
  idle while absent; state dir optional-absent). Found: the stormcert unit never bound /run/stormblock, so #572's forge-trust
  can't seed forge's CA → fixing now (sbrun ro in the unit + stage check). Then: process in stormcert.toml, system-data identity/
  (own volume in 30-kube, optional), stage check, ENROLLMENT.md; #490 (forge side) separate.
  **10-28:** 5cbf7dd VM PASS (ONLY=stormpump stage + user-words; sbrun ro in the stormcert unit). Filed stormcert#128 (no priority yet; P0 for the master to set).
  **11-06:** stormcert#128 done. Doing: stormcert-forge-enroll + optional system-data bind + stage check; VM ONLY="stormpump rustkube-apiserver". Left: identity/ + metric = stormcert#139, TPM bind (for the live tests); live = #490.
  **VM PASS 00fcd24.** Stages apiserver + stormpump requested; #486 --after stormcert#139, #490. On #490: stormcert#135, #137 closed, #136 open. Before setting [forge]: stage must show the server stays up with no apiserver.
  Status on #486; --after stormcert#128 (token).
  **11-06:** stormcert#128 still open (P1, no commits on it), nothing to change here until it lands; #486 --after it (own token); P0 asked of the master. Then the plan above: process in stormcert.toml, system-data identity/, stage check, ENROLLMENT.md.

### 2026-10-28 — #372 (P0): 11.89 VM probe — closed

- Causes fixed: stormblock-registry#95 (closed), stormcentral#533 (probes wait for flow-over + image, closed). VM probes pass:
  Dell 12.37 vm_start 1.0 s / warm 1.1 s (C2NR0Q2-1792589217); pvetest1 12.58 + pvetest2 12.58-flowsdn 0.2 s / 0.1 s.
  Import speed under flow-over stays stormblock#330. **Closed 10-28.**

### 2026-10-28 — #673 (P0): 12.57 update stage timed out on pvetest1

- First update past 'update requested' (#604/#656 tokens work); staged + rebooted, then stormupdate's quorum gate read
  http://<node>:2379 (mTLS since #146) for 2 h. = stormupdate#19 (its session fixing: read :2381 metrics). Nothing in stormcos.
  Status on #673; --after stormupdate#19 (token). Also proves #604's delivery end to end up to the gate.
  **11-06 correction:** nothing was staged or rebooted (stormupdate#19: `Done` = the row from before the run; the gate comes first). Fix 33c7dec in 12.61; #673 --after stormupdate#19, closes on the first run through this stage (needs N+1, #774).

### 2026-10-28 — #129 (P0): VM images from forge — closed

- Items 1/2/4 done earlier (vmimages by default + node mode vco#18; operator asks forge itself, no MEDIA_MIRRORS; Fedora only =
  vco 2e03586). Proof read anonymously from fresh 12.58 installs: pvetest1 (cilium) + pvetest2 (flowsdn) CloudImage fedora-44
  source=forge, golden media-28680fe5b371 held, Available ~25 s after creation, the only CloudImage; vm_start 0.2 s, warm 0.1 s.
  Dell off (not re-checked there). **Closed 10-28.**

### 2026-10-28 — #665 (P1): arm64 port, Orion O6N — umbrella

- Children: stormcos#666 (kernel goldens), #671 (stick arm64), #669 (GPU/NPU later), stormcentral#1118 (arch dimension),
  stormbootx#172, stormnic-realtek#2, stormcentral#1119 (closed); stormuefi aarch64 filed once #1118 has the arch dimension.
  Done here: HW-RADXA-ORION-O6N.md "The port" (children table, scope). Open until the O6N boots an arm64 release. Board step = owner's lspci.
  **10-29:** #666 recipe done (e667e6b) → stormcentral#1153, stormblock#514 added; status on #665. Still waits on the children.
  **11-06:** stormcentral#1118 on main, so filed stormuefi#69 (BOOTAA64.EFI). Owner's lspci = wait-owner --action on #665; on Done: #665 --after the open children. #671 P2.

### 2026-10-28 — #660 (P1): loglevel=3 on the release line — needs the master's A/B boots

- image.toml cmdline has no loglevel/quiet (3 consoles, 8250 synchronous in 7.2). Measure first: same release ± `loglevel=3` on
  pvetest1 + Dell (master's compose/install). Plan on #660; rec. loglevel=3, not quiet. Then one commit (cmdline + cmdline-fits + BOOT.md).
  **11-06:** from X9 consoles: kernel phase 5.7-7.2 s, 5.2 s of it serial (backlog 14.3 KB = 1.24 s predicted, 1.26 s seen; lines paced at 11,520 B/s). loglevel=3 hides the 2 lines stormcentral's bootphases.rs reads (falls to network-log markers). Numbers on #660; asked the master for one z-stream on a blade; wait-owner --until they report.

### 2026-10-29 — #682 (P3): kubelet live-migration settings — wait for multi-node

- Pair must be cluster-issued (both nodes trust it) = after stormcluster#21's join; --stormstorage = cluster stormstorage
  **11-06:** unchanged; stormcluster#21 worker join built, not run on nodes; #682 --after stormcluster#21, #354 (own token).
  (stormstorage#56, #354). No host firewall today (49152–49215 open), noted on #558. --after stormcluster#21, #354 (token).

### 2026-10-29 — #662 (P3): mTHP trial with #660's A/B; hugetlb = no pool reserved (policy, later)
  **11-06:** no longer shared with #660 (would blur it); separate pair after it, master's. wait-owner --until they report.

- thp_anon=64K:always needs measuring → share #660's A/B (B = loglevel=3 thp_anon=64K:always; boot metrics → #660, VM/stress →
  #662). hugetlb: stormvm supports hugepage guests per VM, but stormcos's cmdline reserves no pool (stormpump RESOURCES.md);
  per-machine via #610's install-config route when wanted. Plan on #662; needs the master's installs (token).

### 2026-10-29 — #481 (P2): the apiserver loads stormcert's CRL

- stormcert's wiring (verified vs real apiserver, fa95bf2): forge-trust --node-crl crl/root.crl; apiserver --client-crl-file
  client.crl,crl/root.crl; server [revocation] apiserver-enforces = true. Stage: argv, server writes root.crl (node-CA signed) at
  start (apiserver waits 120 s for it). VM stage apiserver.
  **Done 10-29:** 3ebca92 VM PASS (argv, root.crl written ≤8 s node-CA signed, enforces). `shipped` needs a token.
  **Closed 11-06:** live on 12.61 pve installs: apiserver checks 2 CRL files. No real revocation yet (stormcluster's split).

### 2026-10-29 — #638 (P2): stormgit carried, optional (as #140/#390)

- image.toml member + slab golden + [mounts] stormgit:/p/stormgit + optional (compose drops it while no golden, stormcentral#81);
  stage loop + OPTIONS.md. Registry entry (start=false) = master's (stormgit's session asked); catalog entry = stormcos-options.
  VM stage ONLY=stormpump.
  **Done 10-29:** 7971e6b VM PASS (stormpump stage, slab/cmdline-fits, user-words). Filed stormcos-options#15 (catalog entry).
  **11-06:** 12.61 carries it (4ccc901). #638 --after stormcos-options#15 (own token).

### 2026-10-29 — #661 (P2): DEFERRED_STRUCT_PAGE_INIT — measured; filing is the owner's

- From bootlog consoles (7.2.x fc44): X9 64 GiB 472–481 ms (memmap 182 + buddy ~295), server8 128 GiB 871 ms (~6.8 ms/GiB;
  R6415 256 GiB ≈ 1.7 s). Dell/pve captures have no kernel timestamps. BOOT-TIMING.md section. Worth it → request drafted on #661;
  sending to Fedora (kernel-ark MR / bugzilla) is outward-facing under the owner's account → wait-owner (token).

### 2026-10-29 — #187 (P2): the new forge waits on the EPYC machine

- Owner 10-28: the forge is the incoming EPYC box, not a pve VM; off the P0 line until it arrives (stormraid#49 retargeted).
  Blockers closed (sc#416, sc#225, stormraid#42/#45; #293 shipped). FORGE.md updated. wait-owner --until it arrives (token).

### 2026-10-29 — #176 (P2): the SA pair is cluster material

- stormcluster#38 closed (promote carries the seed's pair, installed before the role flips; join not built = stormcluster#21);
  rustkube#223 built (multi-key verify). Gap: keys loaded once at start → promote to an existing master (#67) / master join leave
  the running apiserver on the old key → filed rustkube#298 (follow the files). CLUSTER.md. Live = two masters, after #21.
  #176 --after rustkube#298, stormcluster#21 (token). Nothing to change in stormcos's goldens.
  **11-06:** rustkube#298 closed (9090e15). Nothing to change; #176 --after stormcentral#360, asked to include a promote to master.
  **11-07:** #360 closed worker-only. Filed stormcentral#1272 (cluster-test promote + tokens across both apiservers, no restart); told #1271 (its three-master waits on #1272, not on stormcos). #176 --after stormcentral#1272; priority asked of the master.

### 2026-10-29 — #49 (P2): sectionsystems — the node unit waits on the 9103 clash

- stormcos part = #227 (unit), blocked by stormlb's [api] 127.0.0.1:9103 (stormlb#30, idle since 10-10). Both ends are registry
  config (stormlb api.listen, stormcluster endpoint.stormlb_url) → master's two edits + goldens (commands on #227, 9110 if free).
  Then #227's unit + stage check. #49 --after #227 (token).
  **11-06:** unchanged; #49 --after #227 (own token); master asked again.

### 2026-10-29 — #659 (P1): stormcluster may ask PID 1 to reboot

- stormpump#71 request dir bound into stormcluster (`stcreq`, own name: stormupdate's `stureq` comes later and is conditional);
  stage check; CLUSTER.md (leave = reboot into stormblock#291's ticket). VM stage ONLY=stormpump.
  **Done 10-29:** dc252b4 VM PASS (stormpump stage incl. the stcreq check, user-words). `shipped` needs a token.

### 2026-10-29 — #568 (P1): stormcluster may patch nodes/status

- 87-stormcluster.yaml + nodes/status get/patch (KernelImageAvailable, stormcluster#47); stage check; VM stage apiserver.
  **Done 10-29:** ea82b2e VM PASS (apiserver stage + check, storage-rbac). `shipped` needs a token; live = no 403, condition on Node.
  **Closed 11-06:** live on pvetest2 12.61-flowsdn: KernelImageAvailable True (MiscDevicePresent), no 403 on the 12.61 installs.

### 2026-10-29 — #668 (P1): flavour switch keeps cilium's objects = rustkube#236

- Applier never prunes (rustkube README); rustkube#236 (P2) = prune Reconcile objects it applied, at start. stormcos labels already
  (render: every object Reconcile). Noted on #236: dangling /pallets/cilium links on flowsdn = "not named"; prune only its own.
  #670 closed 10-29 as dup of #668 (its CRD point: shipped CRDs pruned too; operator-made CRDs stay served). #668 --after
  rustkube#236 (+ P1 ask) (token).
  **11-03 (handed again; both directions now, owner's operator 10-29):** rustkube#236 still open, no commits. Found: the applier reads
  the mode from **annotations** only (manifests.rs Mode::of); upstream + 16 stormcos manifests (47..99, network-flowsdn) use the
  **label** → EnsureExists in practice, and a Reconcile-scoped prune would skip them; flowsdn's own deploy/stormcos/manifests carry
  no mode → flowsdn → cilium never pruned. Doing: file rustkube (label too) + flowsdn (Reconcile on its objects), note on #236,
  status on #668; --after all three (token).
  **11-03:** filed rustkube#299 (mode label) + flowsdn#388 (Reconcile on its objects); noted on rustkube#236; status on #668.
  Master: P1 both, #668 --after rustkube#236, #299, flowsdn#388. Nothing to change in stormcos.

### 2026-10-29 — #666 (P1): aarch64 kernel goldens (O6N)

- Probe on a build VM: Fedora 7.2.13-200.fc44.aarch64 has ARCH_CIX=y, PCI_SKY1_HOST, PINCTRL_SKY1, CIX_MBOX=m, ACPI, EFI_STUB, SCMI,
  R8169=m, NVME_TCP=m, UBLK=m, IO_URING, PL011/8250; linux-firmware has 43 rtl_nic files; even sky1-orion-o6.dtb. No custom kernel.
  Doing: GOLDEN_ARCH (x86_64 default, arm64=aarch64) in the kernel path: RPM arch, --forcearch, archive/Koji URLs, key file,
  @@ARCH; non-x86 = kernel set only (refuse others, no initramfs: stormcentral's from an aarch64 stormblock); requirements +
  kernel-requirements-aarch64.txt (O6N); harness passes GOLDEN_ARCH + ELF-arch check. stormcentral refuses aarch64 stage goldens
  by name today (#1118) → file there; aarch64 initramfs (r8169, rtl_nic, nvme-tcp) → stormblock/stormcentral.
  **10-29:** e667e6b VM PASS (4 goldens, 5589 modules aarch64, r8169/cix-mailbox/nvme-tcp core, rtl_nic, 20+13 options, signed).
  Filed stormcentral#1153 (stage aarch64 kernel set), stormblock#514 (aarch64 initramfs). #666 --after both (token).

### 2026-10-29 — #286 (P0): stormcert's external CSR signer on

- Unblocked (rustkube#199 --csr-external-signer-names; #289 root = node CA). Doing: stormcert server --config
  /etc/stormcert-server.toml ([kubernetes] loopback, tier-0 CA, stormcert-signer pair; [csr-signer] kube-apiserver-client (+
  stormcentral#464's runner), -client-kubelet, kubelet-serving → root), mint stormcert-client-stormcert-signer (server
  depends_on it: creds read once), 84-csr-signer.yaml (upstream external-signer RBAC, 3 signers), cm flag. No Policies: none
  can be seeded at start (API only, no shell) and no kubelet files CSRs today → file stormcert. Stage checks; VM stage.
  **10-29:** ab67dcb + aa3e785 (config needs tier + trust-domain: the stage caught it, #681 closed itself); VM PASS aa3e785.
  Filed stormcert#129 (Policies from config; re-read [kubernetes] pair). Golden = wave. Live = stormcentral#464's runner gets a
  signed pair on a release; `shipped` needs a token.

### 2026-10-29 — #636 (P1): stormfn in the image

- stormfn#22 code done (3bd8305, :9109, /healthz, CA + token, CRDs at start), but its goldens (#631, newest 954623c1532b) record
  no stormd = not a service yet: the registry switch is the master's (stormfn's session sent it 10-21). Image members + unit wait
  for it (a binaries golden starts nothing). Doing now, independent: 98-stormfn.yaml (stormfn deploy/rbac.yaml verbatim + addon
  label; note: cluster-wide secrets get/create/patch), stormcert-sa-stormfn → /data/stormcert/stormfn.token, stage check, SECURITY.
  **10-29:** 7cd5825 VM PASS (apiserver stage: mint exit 0, 0600, RBAC; storage-rbac; user-words). Status on #636. Waits on
  the master's registry switch (stormfn → service :9109); then image.toml + mounts + unit/start (add-component.py) + stage.
  **11-06:** still kind=binaries. Exact entry on #636, master asked again; wait-owner --until they name the image.

### 2026-10-29 — #250 (P1): storage security — enforcement waits on a node proof

- Built: children closed, 47-storage-rbac, callers on storage-admin SAs (#296, sc#27, ss#47, sd#46). Left = #368 (drop
  STORMBLOCK_ADMIN_GATE=audit) after a node's /run/stormblock/engine/audit.log shows no node-token allowed-audit-only; only
  readable by a test suite (master 10-07) → filed stormcos_qa#79 (short mounts audit.log). Then master's test run on pvetest1,
  then #368's one-line change + stage check + stormpump. #250 --after #368 --after stormcos_qa#79 (token).
  **10-29 (#368 handed):** stormcos_qa#79 untouched; nothing to do until its run; change not to main before it. Status on #368.
  **11-06:** still untouched; #368 --after stormcos_qa#79, #250 --after #368 (own token); P1 asked of the master. #271 closed today, so test runs fetch again.

### 2026-10-29 — #93 (P1): PB/EB scale tracker — re-measure

- Children since 09-28: closed stormblock#155-#158 (compaction, paged index, 64-bit, extent classes), #208, #300 (mkfs v4.1.1, dir
  backing), #308 (mirror EIO); rkn#67/#62; stormdrive#6; mkfs#9/#11; stormcos#92. Open: stormblock#307 (restart 22 min, P2),
  stormcos#151 (shipped, release), mkfs.ext4.rs#12 (bigalloc, P3). Doing: pb-scale pinned to stormblock v23.2.0 (be07ea3),
  FS_DRIVE knob; two VM runs: A default (shelf/fs/pb), B FS_DRIVE=1P "256T 1P" LARGE; then SCALE.md refreshed, status on #93.
  **10-29:** A PASS 4c671ac (471 s; restart 3.5 s, 1.2 MiB/PiB, mirror degrades). B: 1P = '1024T' (API); 256T clone clean
  before writes, corrupt after (4/4) → stormblock#512; my fsck check passed any 200 (fixed 0b18fa0). #680/#652 closed. SCALE.md
  refreshed. Doing: 1024T run (expect-fail); then status on #93 (stays open: #512, full-drive RAM unmeasured, #307 close-able).
  1024T: engine SIGKILLed (OOM, in-memory drives on 16 GB) → needs BACKING=1 run; engine-death tail added 3b2d57a. Status on #93.
  Filed stormblock#513 (full-drive RAM re-measure). #93 stays open --after stormblock#512, #513 (token).
  **11-06:** neither moved; #93 --after both (own token), priorities asked of the master. Then FS_DRIVE=1P pb-scale at the fixing stormblock, SCALE.md.
  **11-10:** stormblock#512 closed (v24.0.1: mkfs-ext4 v4.1.3 meta_bg descriptors; bare + volume 256T clean in stormblock's own check), #513 closed. Doing: pb-scale at STORMBLOCK_REV=v24.1.1, B1 FS_DRIVE=1P FS_ENGINE_SIZES=256T (files into the clone, fsck), B2 1024T BACKING=1 (16 GB VMs); then SCALE.md, close or name what's left (#307 restart, mkfs.ext4.rs#12 bigalloc).
  **Paused 11-10 for P0 #904.** First runs failed on my settings (256T: FS_CAP 600 < 600 s format; 1P: fs engine forced in-memory → -9). Fixed: FS_BACKING knob (70e9bb3). Reruns launched: tmp/pb93b-256.log (FS_CAP=1500), tmp/pb93b-1p.log (FS_BACKING=1, FS_CAP=2700). On return read them, SCALE.md, close/name what's left.
  **Closed 11-10:** 256T PASS at v24.1.1 (647 s, clone/files/fsck clean); 1 PiB past ENGINE_S twice → #927 (P3). SCALE.md updated. #926/#920 = my runs, closed.

### 2026-10-29 — #678 (P0): kernel → 7.2.13-200.fc44: passt, qemu

- Same fc44; neither recipe reads KERNEL (build VM's signed Fedora packages; qemu = QEMU_MODULES since #651). Doing: VM stage
  ONLY="qemu passt"; close if PASS (the wave stages them for the new n-v-r).
  **Closed 10-29:** VM PASS ad83660 (qemu 10.2.2-1.fc44: 6 modules, 85 signed pkgs, fits 112M; passt own loader).

### 2026-10-29 — #677 (P0): kernel → 7.2.11-200.fc44: gpu, misc, passt

- Same fc44; gpu/misc take KERNEL= (signed RPMs, archive/Koji fallback #578); passt reads no KERNEL (#658). Set already moved on to
  7.2.13 (#678). Doing: VM stage KERNEL=7.2.11-200.fc44 ONLY="modules gpu misc passt" (+ kernel-requirements); close if PASS.
  **Closed 10-29:** VM PASS b64f0a1 (kernel from the updates archive, 20 options; gpu 14 / misc 1450 modules; passt own loader).

### 2026-10-28 — #664 (P0): cilium's six init containers, a root clone each (2–8 min on server1's SMR)

- 60-cilium-agent.yaml is stormcos-cilium's render, copied verbatim (#482): the fold = stormcos-cilium#39 (filed 10-21, P2). Evidence
  + order constraint on #39; status on #664. Needs the master: #39 → P0, #664 --after it (no token). After #39: copy its render,
  VM stage apiserver, golden = wave; close on a server1 reboot with one init root.
  **10-28 later:** stormcos-cilium#39 done (a1801f2: one `cilium-init` running the six steps). Copied verbatim; VM stage apiserver.
  **Done 10-28:** 0321573 VM PASS (apiserver stage: 39/29 manifests, render checks, pinned-commands; user-words). Golden = wave;
  `shipped` needs a token. Watch: cilium-init's 6 step lines; cni-path mounted twice (new to rustkube-node). Close on server1 reboot.

### 2026-10-28 — #658 (P0): kernel → 7.2.10-200.fc44: passt

- Same fc44 release; the passt recipe reads no KERNEL (build VM's Fedora package, own loader), the wave's stage key carries the
  kernel n-v-r and restages it (as #630/#651). Doing: VM stage ONLY=passt to show it builds today; close if PASS.
  **Closed 10-28:** VM PASS 4a84e98 (passt 0^20261002.gcba3570-1.fc44 via own loader, 2 signed pkgs, 30 s). Wave stages it.

### 2026-10-21 — #648 (P2): HDD raft timing, backup sizing

- Timing: FASTETCD_HEARTBEAT_INTERVAL/ELECTION_TIMEOUT in fastetcd's env_default (250/1000 defaults; not everywhere: a lone
  member waits one election timeout per start); stormcluster sets 1000/5000 on HDD masters (CLUSTER.md) until fastetcd#167.
  Backups: RETAIN=2 in etcd.yaml, fastetcd-backup 2G→3G. Doing: VM stage fastetcd + fastetcd-backup, slab-fits, user-words.
  **Closed 10-21:** VM PASS be5d7b5 (slab 14801/16384 MiB; env.d keys; 3G blank). HDD masters' values = stormcluster#73.

### 2026-10-21 — #647 (P2): 83 ublk mounts per boot — waiting on the owner
  **Master 10-22: B** (one node log volume). **11-06:** mounts now pve 0.3-1.6 s, server1 11-13 s, server7 15.9 s; B ≈ 3 s on HDD (est.). Plan on #647 (node-logs blank at /l with dirs, drop 21 members, stage checks, master's registry step). Held until #826 is read on a release (too many boot changes in that one, and it is B's baseline); #647 --after #826, #826 seen on 12.64 (79 mounts, 0 failed), pod from a clone = rustkube-node#332, #826 --after it. B also needs: registry node-logs first, add-component.py + ADDING-A-COMPONENT. Lazy attach done (#826).

- 84 mounts: 20 -logs (system half), 19 -data (data half), 4 optional. Lazy attach of the 4 optional = rustkube-node#294 (kubelet
  needs /pallets/<name> mounted today: local_path_in, golden_of). Logs: asked A merge into -data / B one /l volume on the system half
  (rec.) / C keep. needs-owner set; wait-owner needs this session's token.

### 2026-10-22 — #656 (P0): stormupdate's catalog token (stormcentral#1094)

- stormpump#185 writes install-config's stormupdate.catalogToken to /state/config/stormupdate/catalog-token; that dir is already
  bound ro into the unit at /etc/stormupdate/install (#604), so the in-container path is /etc/stormupdate/install/catalog-token
  (not /state/…, the issue's). stormupdate reads catalog.token_file once at start; missing/empty = no bearer. No catalog URL file
  in stormupdate (catalog.url only) → filing on stormupdate. Doing: registry line on #656 for the master, unit comment +
  INSTALL-CONFIG rows, VM stage ONLY=stormpump + user-words. Live = #604's testhost update past 'update requested'.
  **Closed 10-22:** e55a3d1, VM PASS (user-words, ONLY=stormpump stage); line on #656 for the master (with #604's); stormupdate#27
  (P1, url_file + per-request token). #604's live update run covers it.

### 2026-10-21 — #651 (P0): kernel → 7.2.9-201.fc44: qemu, passt

- Same fc44 release, recipes read no KERNEL; the wave stages them. But VM stage FAILS now: 'qemu: 222836K does not fit 112M' —
  the rebuilt build-VM template has Fedora's whole qemu (40 modules, 230 pkgs). Fix: QEMU_MODULES list (4 displays + ui-opengl +
  ui-spice-core = the 6 it had), copy + provenance + key. Doing: VM stage ONLY="qemu passt".
  **Closed 10-21:** VM PASS e37339a (6 modules, 91 libs, 85 signed pkgs, fits 112M; passt via own loader). Wave stages them.

### 2026-10-21 — #637 (P2): show each NIC's MTU (boot log + metrics)

- DHCP side done (master set mtu 9000 on g16 reservations). Boot log = stormpump#184 (lease MTU applied silently, network.rs ~1417);
  metrics = cadvisor#29 (MTU in machine info, no gauge). Then METRICS.md row + check-metrics line. #637 --after both (token).
  **11-06:** reservations inherit the pool's 9000 (pvetest2); boot log shows each NIC's MTU; metric still missing.
  **11-07:** cadvisor#29 done (32b167d: machine_nic_mtu_bytes/speed). Doing: check-metrics NIC line + EXPECT_MTU, LEVELS filter, check-metrics-nic.sh stand-in test, METRICS row; VM. pvetest1 12.7x boot log: stormpump's NIC table with mtu, `mtu 9000 on stormbr0 (from DHCP)`; forge1 flow-over path MTU 9000. stormpump#184 = done in effect (its to close; comment there was refused). **VM PASS a7fc988** (check-metrics-nic, user-words); `shipped` (proof: :9096 machine_nic_mtu_bytes at 9000). #637 --after cadvisor#29, stormpump#184 (own token). Then METRICS row + check-metrics.

### 2026-10-21 — #646 (P1): cilium bring-up 19–40 s; veth 'file exists' ×17

- pvetest1 12.42 bootlog: after a reboot the kubelet ADDs before the agent runs because 05-cilium.conflist survives on cni-netd
  (#470); the ADD leaves a host veth the DEL can't remove (no endpoint), retries on the same sandbox → 'file exists'. Doing:
  cni-stale-config one-shot (stormd rm) before the kubelet, stage check. File: rustkube-node (fresh sandbox after a failed ADD,
  as upstream), stormcos-cilium (fold the 7 init containers; master's ask). VM ONLY=rustkube-node.
  **10-21:** VM PASS b3268b9 (applet run: removes 05-cilium, keeps 00-flowsdn, absent = exit 0). Filed rustkube-node#293 (P1),
  stormcos-cilium#39 (P2). Closes on the next pve install with this rustkube-node: no veth 'file exists'.
  **Closed 11-06:** 12.61 pvetest1: one init, cilium → coredns 4.3-5.8 s on reboots (12.0 first boot), file exists 1 per boot (~0.5 s, on the first ADD; data on rkn#293), CNI time = stormcos-cilium#38/#626.

### 2026-10-21 — #635 (P1): fastetcd membership from env.d (stormcluster#21)

- FASTETCD_NAME/INITIAL_CLUSTER/_STATE added to fastetcd's env_default (defaults default/""/new) → @@VAR@@ in the etcd pod;
  static-pod.sh: empty allowed where the default is empty, [ ] for IPv6. Placer test + stage check; docs. Doing: VM run
  (placer + ONLY=fastetcd stage + stormpump stage for the placer under the golden's busybox); then fastetcd + stormpump goldens.
  **10-21:** VM PASS a7ac474 (placer: SNO defaults, join, IPv6; stage; user-words) + negative control (old placer fails the test).
  PAIRING: new fastetcd + old stormpump = etcd pod refused (empty default). Next wave builds both; then add `@@SHIPS_WITH fastetcd
  stormpump@>=<that golden>` in the fastetcd stage, then close #635. Master told on #635.
  **10-28:** wave built both: stormpump a98e2c518b83/b954ec5b4ade at a146a8e (placer with a7ac474). Doing: `@@SHIPS_WITH fastetcd
  stormpump@>=golden-stormpump-b954ec5b4ade` in the fastetcd stage; VM stage ONLY=fastetcd shows the line; close.
  **Closed 10-28:** 58b8ab5 + 4da39e1 (stage check waits for /readyz: fastetcd#176's early :2381 broke it, #674). VM PASS 4da39e1
  (placer, stage fastetcd@cc5874a with the line, :2379/:2380 mTLS, user-words). fastetcd golden = next wave (no token to request).

### 2026-10-21 — #632 (P1): server1 12.37 SA 403s (cilium-certs, stormraid)

- rustkube applies manifests.d before listening; a deny is re-checked against the datastore and fails closed when it doesn't answer
  (rbac_engine.rs). 12.37 writers healed after 7 runs (~66 s, console l.2172); 12.40 clean (stormblock#475's I/O fix). Analysis on
  #632. Nothing to change here. Closes on the next clean X9 reboot (also needs stormblock#487); --after stormblock#487 (token).
  **10-22:** 12.49 denials = rustkube#293 (closed 995a3b6, golden-rustkube-apiserver-01a3affcd023: waits for the store, retries
  manifests, 503 not 403). Writers restart on failure, so nothing here. --after-release rustkube>=995a3b6 (token); close on that X9 reboot.

**Releasing and reinstalling:** the master's, through stormcentral
(`release compose/publish`, `testhost install`). This session builds goldens,
tests with sc-build, and says what's ready on the issue. (Until 09-26 it was
`deploy/release.sh` and a root reinstall script on dev.)

### 2026-10-21 — test/performance crawl since 10-14

- Samples: Dell 12.27/12.37; pvetest1/2 12.27–12.37 (tmp/crawl1021: cmp.py, ser.py). Filed stormvm#103 (stormcos_qa vm-waves
  failed-start: a VM with a second, SR-IOV NIC reached Running on 12.21-flowsdn; stormvm medium passes on cilium). P2 asked of the
  master via `note` (this token can't prioritise other projects). Tracked: Dell 12.27 first boot 609 s = stormblock#448 (+ the new
  laid-report timing stormcentral#891); Dell 12.37 warm claim = #626, reboot network workloads 128.8 s = rkn#191 (commented);
  12.30 pve = #596; 12.36 not-all-ready = #619; test runs: forge pull 502 = stormcentral#697/#271, stormpanel#7, flowsdn#387,
  rustkube rigs #277. pve one-offs (12.30/12.33 first boot, 12.35 VM guest-up 20 s) = noise (both VMs at once, next run normal).
  No CI anywhere since 10-10. server1 12.37 install still running at 14:30Z.

### 2026-10-21 — #630 (P0): kernel set → 7.2.9-200.fc44, qemu/passt had no golden for it (12.38 refused)

- The wave half is stormcentral's and done (stormcentral#1058, 4d2e909): the wave stages kernel-tied members itself (qemu,
  passt; keys carry the kernel n-v-r), compose never falls back to an older kernel-less qemu. Master: no hand staging.
- stormcos's recipe takes qemu/passt from the build VM's Fedora packages and reads no KERNEL; 7.2.9 is still fc44, so nothing
  changes for them. cloud-hypervisor (static upstream) and cni-bin are not kernel-bound. Doing: VM stage ONLY="qemu passt"
  (provenance, signed packages, passt runs via its own loader) to show they build today; then close, the wave builds them.
  **Closed 10-21:** VM stage PASS at 6a4dc78 (qemu 10.2.2-1.fc44, 83 signed pkgs; passt 0^20261002 via own loader); goldens.md
  f3d9895. No stage requested (master: the wave builds them); 12.38's compose = stormcentral#1058.

### 2026-10-21 — #626 (P1): Dell 12.37 warm claim probe 1.9 → 9.5 s, all sandbox/cni

- Logs read (anonymous apiserver pod logs, console syslog; tmp/626-*): the stall is inside cilium-cni, between the veth
  (agent "node addresses updated") and its Create endpoint request; agent endpoint work 0.1 s. Only for warm-probe claim pods
  p1–p5 (9.8 → 4.9 s), whose ublk device appears in the gap (stormdrive add ublkb98 +2 s); no-claim pods and stress claim pods
  (attach done before ADD) 0.1–0.2 s. rustkube-node unchanged since 10-14. Analysis + root sampling commands on #626.
  Next = the master's root sampling on the Dell (/proc/<cilium-cni>/stack, cilium-cni.log) → owner by the lock it waits on.
  **10-21 later:** Dell engine digests done (24 intact, 0 left) → cheap test posted: one new-claim pod now; fast = golden check (stormblock#472/
  stormcentral#1052), slow = root sampling. Both are the master's (pod on the Dell / root).
  **10-21 P0 (master: X9 server1 install fails, agent down after reboot):** server1 bootlog (server1-1792589217, readable on this VM):
  cilium pod's 7 inits get root clones in 21–30 s after the reboot (first boot 2.4–4.4 s); stormblock clones 10–20 s 'no tracked
  lock (I/O)' on an SMR HDD → stormblock#475 (evidence, ask P0); kubelet notices init exit at next pod sync, 2 min 38 s →
  rustkube-node#285 (P1, filed). Agent first line 12.5 min after its pod. Not cilium config (stormcos-cilium#38 told).
  #626 --after stormblock#475, rustkube-node#285; closes on a hardware reboot with cilium up in ~1.5 min + Dell warm CNI ~0.1 s.
  **10-21 later:** stormblock#475 (v21.2.2) + rkn#285 shipped in 12.40; server1 12.40 still fails, differently: after the reboot the
  kubelet deletes a fresh cilium root (stormpump VolumeRegister timed out 30 s), and the cilium golden is then refused for every clone
  (#370 'map slots its slab does not count', 45×). Filed stormblock#487 (P0, delete leaves the golden a count short) and stormpump#181
  (P1, VolumeRegister 1–7.5 s, 30 s timeouts on HDD). #626 --after stormblock#487.
  **10-22:** #487 + stormpump#181 closed; 12.49 server1 (system half relaid with the fix) still fails after the reboot:
  coredns CNI ADD killed at 60 s on the same sandbox = rustkube-node#293 (P1); apiserver 0/114 manifests + 403s ~50 s = rustkube#293
  (P1; also #632's denials, cilium-secret one-shots exit). Nothing in stormcos. Status on #626; --after both (token).
  Blocked here: this session has no token of its own (predates #829: no sessions/stormcos-token); the CLI falls back to the
  agent token, which the rules forbid → no wait-owner/propose from this session until it restarts.
  **10-28:** 12.52/12.54 server1 reboot: cilium-agent 0/1 = stormblock#502 (P0, ublk reads a deleted volume → EIO on cilium's
  init root); rustkube#293 closed (403 window gone); rkn#293 still open. Status on #626. --after stormblock#502, rkn#293 (token);
  close on server1's 7.2.10 re-run with cilium up ~1.5 min + Dell warm CNI ~0.1 s.
  **10-28 later:** 12.55 server1 reboot: apiserver 1005 s = fastetcd's first start killed at 600 probes (pre-1.36.1: :2381 closed while
  repairing), second start 210 s (repair 177 s). Fix = fastetcd v1.37.0 (cc5874a, quick-repair commits + /livez while starting),
  no golden yet (newest at 889dae2, before it). etcd.yaml probes fit v1.37 (no change). Next: fastetcd golden (wave), release,
  server1 re-run; --after-release fastetcd>=cc5874a (token). Then #664 (stormcos-cilium#39), rkn#293.
  **11-06:** server1's half met (reboot → apiserver 177.7 s on 12.58, 217.8 s on 12.61; not-ready list = #668's flowsdn). Dell warm claim still sandbox 6.7 s on 12.58: Cilium's endpoint-create limiter, fix = stormcos-cilium#38 (option A, not made; P0 asked of the master). Its item is held after #626 (circular, --after refused): master asked to lift it; #626 wait-owner --until they say so, then --after #38. Then copy the render, VM ONLY=rustkube-apiserver; close on a Dell reboot with warm claim sandbox ~0.1-0.3 s.

### 2026-10-19 — #619 (P0): 12.36 snapshot-controller CreateContainerError (mine, #357)

- A pinned golden is a raw root with no image config, so the runtime has no Entrypoint: 93-snapshot-controller.yaml gave args only.
  Upstream (registry.k8s.io config at d1ab1b09) Entrypoint ['/snapshot-controller']. Doing: `command: ["/snapshot-controller"]`;
  deploy/test/pinned-commands.py (every container whose image is a pinned golden names its command; run by stage-build on the
  apiserver's manifests.d and alone on deploy/manifests); VM stage apiserver; golden; tell master (12.36 tombstone/implicate).
  **10-19:** 016e242 + bb0ad0b (CLUSTER.md user-words, my #357 line); VM PASS (guard, negative control = args-only refused, image-pins,
  user-words, apiserver stage); #620 (my shallow-clone test cmd) closed; stage build 7f9e2fe71f7c (--no-wait). Then #619 + `shipped`.
  **Done 10-19:** golden-rustkube-apiserver-7f9e2fe71f7c (#618's body still named 2b0b7b75e3c4 at 11:02Z; compose rolls forward to the newest);
  #619 `shipped`, master told on #619 (12.36 tombstone theirs). Lesson: my #357 VM run lacked user-words and any run of the pod.

### 2026-10-18 — #390 (P3): the optional servers' images in releases

- nextnfs + nfsop done under #140 (af12258). Doing: smbop + rocketsmbd the same way (catalog `image: smbop` /usr/sbin/smbop;
  smbop's pods run `rocketsmbd` /usr/sbin/rocketsmbd): system1 members, `[mounts]` /p/<name> + optional, no blanks (pods use PVCs;
  the issue's -data/-logs would be mounted and unused, cf. #592), no boot.d; stage check loop over all four; registry start=false;
  OPTIONS.md. VM stage stormpump; golden after the pause with #140's.
  **10-18:** 4d2d629, registry start=false, VM PASS (84 mounts, 9 optional); status on #390 (blanks not carried, why);
  wait-owner --until the pause. After it: one `component stage stormpump` covers #140/#390/#456/#256, then `shipped` each.

### 2026-10-18 — #140: nextnfs + nfsop carried, not started

- Blockers closed (stormcentral#86/#81/#93, options#2–#5: operator = Deployment from its golden, image `nfsop`; nfsop's pods run
  image `nextnfs` /usr/sbin/nextnfs; runtime roots by name at /pallets/<name>). Goldens nextnfs-86a8398ee865, nfsop-5110d528cef5.
  Doing: image.toml system1 members nextnfs + nfsop (no blanks: pods, not stormd units; no boot.d), slab.golden `optional = true`,
  [mounts] nextnfs:/p/nextnfs nfsop:/p/nfsop; build-goldens writes `?` for optional as for editioned (a release without the
  golden must still boot); stage check (both `?`, no start line/spec); registry start=false both; OPTIONS.md; VM stage stormpump.
  stormpump golden after master-a2's pause. Close on stormoptions showing nextnfs Available on a release (enable = options#1).
  **10-18:** af12258 (optional = `[mounts] optional`, stormblock GoldenSpec refuses unknown keys); registry start=false; VM PASS
  (stage stormpump, check-image-spec, cmdline/slab-fits, user-words); status on #140; wait-owner --until the pause. After it:
  `component stage stormpump` (with #456's, #256's), `shipped`.
  **10-18:** golden-stormpump-88590bf10503 (#602); #456, #140, #390 `shipped`.

### 2026-10-18 — #57: kernel pallet labelled from its kernel — stormcentral's half done

- stormcentral#219 closed 08:21Z (a429975, golden-stormcentral-96cb0c0e186e): compose labels kernel1 from the kernel blob's
  `kernel:nvr`, refuses a disagreeing spec label. 12.35's kernel blob records 7.2.8-200.fc44. No release composed since (12.35 is
  older). Doing: BOOT.md, rerun pallet-label.sh at head, status on #57, `shipped` (closes on a release; check its compose log
  `pallet kernel1 label 7.2.8-200.fc44` / stormuefi ladder).
  **10-18:** checks PASS at dcdbcb6 (+ check-image-spec knew no [mounts], fixed; add-component.py same staleness = #613, P2);
  status on #57; `shipped` (closes on the next release).

### 2026-10-17 — #610: kdump capture initramfs + crashkernel= (stormpump#175) — waiting on the owner

- Kernel path answered: /lib/modules/$(uname -r)/vmlinuz (link into the modules volume at /usr/lib/kernel). Asked on #610: vmcore target
  (A stormblock capture-mode initramfs → data-half `kdump` volume, pallets.md §2 / B network to forge) and per-machine crashkernel=
  (a install-config → stormpump EFI var → stormuefi appends / b engineering release variant / c every release, rejected). Rec. A+a.
  Nothing built; `wait-owner`. Then file stormblock/stormuefi/stormpump/storminstall per the answer.
  **Master 10-17 23:47Z: (A)+(a).** Build after the single-node pacing (P3); file then: stormblock (capture-mode initramfs → data-half
  `kdump` volume, sized RAM+10 %, next boot moves it to system-data logs/kernel/crash/), stormuefi (EFI var → `crashkernel=<n>M
  stormpump.kdump=on`), stormpump (install-config kdump → EFI var; #175 load), storminstall (field); stormcos: image member + docs.

### 2026-10-17 — #456 (P0): app-system-data — stormcos's binds

- Children: stormblock#355 closed (/init mounts system-data at /run/stormblock/system-data, only with a local data half), stormpump#122
  closed but writes /system-data (stormpump#138, P1 open: default → /run/stormblock/system-data), stormdrive#64/#76 closed ([history] dir
  /system-data, never creates it), stormconsole#121 open (history API). Class split = stormblock#361 (owner's questions), not this issue.
- stormcos: stormdrive needs system-data rw at /system-data. stormpump binds are recursive and ro is recursive (exec.rs open_tree +
  mount_setattr AT_RECURSIVE), so the existing `sbrun /run/stormblock ro` shows it read-only only. A boot.d `mount` of a missing source
  stops the container, and diskless boots have none → file stormpump: `mount … optional` (absent source: skipped, target not made).
  Then: 40-services stormdrive `volume sysdata /run/stormblock/system-data` + `mount sysdata /system-data optional`, stage check,
  SYSTEM-DATA.md (path confirmed). Console reads it through its sbrun bind (tell stormconsole#121). #456 --after stormpump#138 + new.
  **10-17:** filed stormpump#172 (P0, optional mount), #138 → P0, both approved; stormconsole#121 told; SYSTEM-DATA.md 5abee5e (user-words
  PASS); status on #456; #456 --after stormpump#172, #138.
  **10-17 later:** both closed (stormpump 094059e optional = spec v13, old stormpumps refuse it: the stormpump golden carries binary +
  boot.d together; 0623a4b default path). Doing: stormdrive `volume sysdata` + `mount sysdata /system-data optional`, stage check, VM run.
  **Done:** a39f9ee + check, VM stage PASS (ONLY=stormpump); docs f09daaf; status on #456; wait-owner --until the pause. After it:
  `component stage stormpump`, `shipped`; close on a node showing boots/kernel/drives/assets via stormconsole#121.

### 2026-10-17 — #548: services wait for their stormcert files on first boot

- stormcentral#798 done (ace725a, today 20:24Z): registry `wait_for_files` → the service golden's stormd process; stormcluster
  (token) and stormdrive (CA + token) set by it, goldens not rebuilt yet (still failing on today's 14:29 pve consoles; vmimages too).
  Doing: `component edit` wait_for_files = what each reads from tier-0 (ca.crt, own token, own serving .crt — stormcert writes the
  .key first): stormdrive +stormdrive.crt, vmimages ca+vmimages.crt, stormlb ca, stormstorage ca+token, stormupdate ca+token. Not the
  console (the log reader must start even if stormcert fails; its line is the engine token). stormd waits for ever, so only files the
  apiserver golden mints on every node. Goldens after master-a2's pause (Sat 10-18); verify each golden's stormd config, then `shipped`.
  **10-17:** registry set (6 services with stormcluster), BOOT-TIMING.md, user-words PASS; status on #548; `wait-owner --until` the pause.
  After it: `component build` stormcluster stormdrive stormstorage stormupdate vmimages stormlb, check each stormd config, `shipped`.
  **16:31:** stormcentral built golden-stormdrive-271db10c765d (stormcos#609; check it waits for stormdrive.crt too, else rebuild);
  stormcluster golden after stormcluster#62 (P1, its own test gate).
  **10-18 (pause over):** forced goldens stormstorage-7a6481c24cfc (#614), stormupdate-ed55733d2c13 (#615), vmimages-aa5519c5682d
  (#616), stormlb-c14b137f939d (#617); stormdrive-271db10c765d (#609) built after the edit. Golden files can't be read back (no command,
  not in forge's registry): proof = first install's console. Table on #548; #548 --after stormcluster#62 (still open).
  **10-21:** stormcluster#62 closed; 12.38's wave built golden-stormcluster-ecd0227730f4 (after the edit) — all six built, nothing to
  request. Dell/server1 keep data (tier-0 pre-exists) and pvetest1's VM is gone: no live proof today. Status on #548. Left: `shipped`
  (needs this session's own token, see #626) and close on a fresh pve install's console of a release carrying ecd0227730f4.
  **Closed 10-22:** pvetest1 (cilium, intent install, fresh slab) and pvetest2 (flowsdn) 11:44–11:48Z consoles: 6/6 services
  'waiting for files' then 'files present — starting' (0.25–2.3 s), 0 service errors/exits; stormraid waits for the apiserver itself.

### 2026-10-17 — #36 (P3): PVC blanks on the node's drive — the medium check

- Blockers closed (rustkube-node#209 10-08, stormcentral#438 10-11, #537 10-17); no medium run since 10-08. Dell off (:6443 down,
  power = master), so rustkube-node medium on pvetest1 (12.32), tmp/36/run.log. Close on a pass (classes the image doesn't ship
  minted on the node's engine, bound, reclaimed); a failure → file on its owner, #36 --after it.
  **10-17:** run bc2f45fa19 never started: pvetest1's sbregistry refuses forge's test image (forge no peer, pull-through off;
  stormcentral#697 path since 10-14, also 6e6b944bac). = #271 → raised to P1 with stormpump#146 (proposed); #36 --after #271.
  **11-06:** #271 closed, runs still stop at the image (stormblock-registry#150's fix needs an install). #36 --after #812; then rustkube-node medium.
  **Closed 11-06:** medium ce5d01a254 on pvetest2 12.63-flowsdn: 4Gi, 16Gi classes bound and reclaimed; 2 fails on rkn#64.

### 2026-10-17 — #604 (P1): per-node stormupdate update-token at install (stormcentral#710)

- Path (as #256): forge per-host install-config, /init writes it on every install claim (stormblock#459); field
  stormupdate.updateToken (storminstall#21); stormpump writes /state/config/stormupdate/update-token, dir made every boot,
  replaced by each install (stormpump#168, --after storminstall#21). All P1, proposed. stormupdate reads update_token_file per call.
  stormcos after stormpump#168: 40-services stormupdate `volume stucfg /state/config/stormupdate` + `mount stucfg
  /etc/stormupdate/install ro`; registry `component edit stormupdate` [api] update_token_file = /etc/stormupdate/install/update-token;
  stage check; INSTALL-CONFIG.md (rows done). Live: fresh test install, token = stormcentral's, testhost update past "update requested".

  **10-21 (P0, master: first update 12.38→12.39 fails 501):** stormpump#168 done. Delivery = stormcentral#1072 (writes the test
  machine's install-config on forge, token first; stormcentral today mints but never serves it). Done here: unit `volume stucfg
  /state/config/stormupdate` + `mount stucfg /etc/stormupdate/install ro`, stage check, INSTALL-CONFIG. Registry line for the master:
  `component edit stormupdate` [api] update_token_file = "/etc/stormupdate/install/update-token". VM PASS ff9d818 (stage +
  user-words). Left: registry line + stormupdate golden (master), stormcentral#1072; #604 --after it (token).
  **10-22:** pvetest1 11:48Z install: 'stormpump: install-config: wrote stormupdate/update-token' (delivery works, #1072 still open).
  Left: registry line + golden (master), #1072, a testhost update past 'update requested'. Status on #604.
  **11-06:** token delivered on every 11-05/11-06 pve install; registry lines set; accepted on the 10-28 run (no 401/501). Nothing left here. Closes on the first passing `testhost update` = stormupdate#19, which needs N+1 (#774); #604 --after stormupdate#19.
### 2026-10-17 — #603 (P0): publish gate "commit … is not a full git sha" on 4 pinned images

- Not ours: the value is the image digest. stormcentral's pinned import records source `pin:digest`; `pin` is no source kind in the
  gate's ops/config.toml, so it gets the git-sha check. pinned-images.txt had full commits at f77591d (the import) and image-pins.sh
  refuses short ones since b9cca33. Filed stormcentral-compliance-operations#151 (P0, rec. `pin` as upstream kind); #603 --after it.
  Close when gate.py golden passes the 4 fstemplate-img templates.

### 2026-10-17 — consistency pass #4 (#65)

- 483 docs / 58 repos changed since 10-09 (nana-* excluded), 9 read-only audits (brief + slices + results in tmp/c65d,
  filer issues.py → filed.json, as tmp/c65c). Then: file on the wrong repo, prioritise, summary comment on #65.
  **Done 10-17:** 31 filed + prioritised (19 P2, 12 P3), 3 comments (stormcos-cilium#32, stormcert#118, stormpump#17); summary on #65.
  Ours: #598 (RaidSet CRD lacks spec.pi, re-copy), #599 (docs + our unblocked ironprom member / regauth mount / console TLS).

### 2026-10-13 — test/performance crawl since 10-10 06:15Z

- New samples: Dell 12.11–12.14; pvetest1 12.11/12.12/12.14/12.16/12.18; pvetest2 12.12/12.13/12.16/12.18-flowsdn. Before 12.18
  everything is inside the known spread (Dell 12.11 325 s once, back at 12.12). Filed: stormblock#421 (P1, 12.18 first boot from
  forge ~2x slower, both pve: flow-over system half 77→148 s, root ready +7 s, apiserver phase 6→15/8→21 s; d00a080..50a34c9,
  #407/#90 suspects), rustkube-node#248 (P2, container-waves cgroups 35→65 after drains on 12.14; passed on 11.88),
  stormcoredns#29 (P2, medium: 0 answers over TCP for 100 endpoints). #555 commented (forge claim gave no reply / took ~31 s on
  the 12.18 reboots). Tracked: 12.18 not-all-ready = #554, reboot crash = stormuefi#62/#555; rigs = rustkube's own; stormvm
  medium = stormvm#28/#56; stormstorage short = its 33a0048 (#8); stormcos-cilium client cert = #286; qa root = stormcos_qa#60;
  nana CI = #146/#93 (no run since #93's fix).

### 2026-10-13 — #560 (P2): timesync console noise

- FALLBACK drops time.cloudflare.com (dup of 162.159.200.1); ntpd 2>&1 | quiet (drops single timeouts, keeps reach 0x00).
  DHCP (site) servers are already first; busybox's "delay too high, ignoring" is its per-packet filter. Test extended.
  VM PASS 44a8e85; stormpump golden staged; `shipped`.

### 2026-10-17 — #536: CSI sidecars pinned

- 5 pins (amd64 child digests + upstream commits, resolved on a build VM): csi-provisioner v5.1.0, csi-attacher v4.8.0, csi-resizer
  v1.13.2, csi-node-driver-registrar v2.13.0, csi-snapshotter v8.6.0; registered optional pinned components; STORAGE-TIERS.md.
  Imports (`component build <name>`) after master-a2's pause; then say the golden names on stormblock-csi#40 and close.
  **Closed 10-18:** 5 goldens fstemplate-img-<digest12>-root-raw, digests = pins; stormblock-csi#40 told.

### 2026-10-17 — #357: snapshot-controller

- stormcentral#272 closed (pinned kind). Pinned v8.6.0 amd64 child d1ab1b09… (index 81e79f20…), upstream 78e32cd8; registered pinned
  component; image-pins PASS. Manifest (upstream RBAC + Deployment verbatim, image /pallets/snapshot-controller, tolerations) in
  deploy/pending/ (shipping it before the golden = failing pods everywhere). Next, after master-a2's pause (Sat 10-18 morning):
  `component build snapshot-controller` (import), then one commit: manifest → deploy/manifests, image.toml member + slab + mount,
  stormpump @@SHIPS_WITH snapshot-controller@>=<golden>; stage apiserver + stormpump; live = controller pod Running (idle until
  stormblock-csi#40's csi-snapshotter).
  **10-18:** imported fstemplate-img-d1ab1b095eb8-root-raw (= pinned d1ab1b09); doing the one commit + VM stage apiserver+stormpump; @@SHIPS_WITH both ways.
  **Done 10-18:** 3b30f0f, VM PASS; goldens stormpump/rustkube-apiserver-2b0b7b75e3c4 (#602/#618, stormpump supersedes 88590bf10503
  for #456/#140/#390); `shipped`. Live = controller pod Running on a release.

### 2026-10-17 — #256 (P1): install-config's files into the units — registry half

- Registry: volume regauth /state/config/registry (stormpump#98 makes it every boot), mount at /etc/registry ro (exists empty in every
  registry golden: no pairing), SBREGISTRY_UPSTREAM_AUTH_FILE; stage check. stormimds: needs /state/config/ssh made every boot →
  stormpump#165 (P2). Console: install_token_file turns :9094 auth on → after stormcentral#807 (#200's no-blind-window rule).
  Golden stages paused by master-a2 until Saturday 10-18 morning: VM test now, stage stormpump after.
  **10-17:** VM PASS 0b93b0d (stage check); #256 --after stormpump#165, stormcentral#807. stormpump golden: next stage after the pause.

### 2026-10-15 — #596 (P1): 12.30 reboot timing regressions vs 12.27

- Kubelet log (stormd /api/v1/logs/kubelet :9085): static pods' startup probes passed one full 10 s period after start; kubelet spends
  3 s before the engine client + 1.1 s volumes before static pods. Fixed: probes startup 1 s × 600, readiness 2 s (d9d1c39, b7bd21e
  recipe note for #515); goldens fastetcd/rustkube-{apiserver,cm,scheduler}-efab8dc99241. Filed rustkube-node#262 (P1), stormcentral#912
  (P2, firmware = pve before stormbootx; #65 fallback not used), stormd#67 (P2, #582 gate restarts every 61 s: sleep capped at 60 s).
  #596 --after rkn#262; re-measure on a release (flowsdn node +6.3 s unexplained).

  **10-21:** rkn#262 closed (stage build 914e949f166a, not in a release yet). Re-measure on a pve install carrying it;
  --after-release rustkube-node (token). stormcentral#912, stormd#67 still open.
  **Closed 11-06:** 12.58 back at 12.27's numbers (node 19-20 s, apiserver phase 2.8-4.2 s); firmware = stormcentral#912. 12.61's new +5 s = stormblock#538 (stand-down 0.15 → 5.1 s at v23.16.0, P1 asked). stormblock is public: no machine names or run ids there.
### 2026-10-14 — HOLD (lifted 10-15: 12.30 passed on pve): no new goldens until 12.30's pve result (master-a2)

- 12.30 is composed and installing on pve; stage no new goldens until its result is in. 0f7069d60cef goes in the next wave.
  Everything pauses Thursday and Friday. Code + sc-build tests are fine meanwhile; `component stage` waits.

### 2026-10-14 — #557: storage-user may delete what it created

- stormblock#422 (creator review; in engines since 12891c0025b2) landed. 47-storage-rbac.yaml + delete, storage-rbac.sh (no destroy/*),
  SECURITY.md. VM PASS 24df942; golden-rustkube-apiserver-0f7069d60cef; `shipped`; stormbootx-test#2 told.

### 2026-10-14 — #565 (P3): passt golden for pod:passt VMs

- build-goldens passt section (copy + ldd closure + loader, PROV_MEMBER=passt trace), image.toml member + slab + mount, stage check
  (runs via its own loader). Doing: VM stage passt+stormpump (+slab/cmdline fits), register component (special, repo stormcos),
  stage goldens passt then stormpump.
  **10-14:** VM PASS 09a713a (fits, passt + passt.avx2 via own loader, 2 signed pkgs); registered (special); golden-passt-9e2de31d398a,
  golden-stormpump-0f778f244857 (ships-with passt + #559 set). cmdline-fits learnt static-pod hostPaths; 3 unused logs volumes = #592.

### 2026-10-14 — #558 (P2): node host firewall in eBPF (stormfw) — waiting on the owner

- Design settled on the issue (HostFirewallPolicy CRDs → CCNP / FlowsdnClusterwideNetworkPolicy (flowsdn#379), boot-time eBPF
  default, audit → enforce; default limits cilium :4240, envoy :9964 to the node network). glennswest/stormfw does not exist and
  this session can't create repos. Asked (A owner creates private+MIT, rec. / B this session / C public); `wait-owner`.
  **10-14:** master did (A): glennswest/stormfw private, MIT, registered paused. Filed stormfw#1 (P2, steps 1–5); #558 --after it.

### 2026-10-14 — #518: where must-gather lives — closed

- Owner chose a separate repo, glennswest/stormgather (stormcos_qa#48; follow-ups stormgather#1–#4, release request #564).
  SYSTEM-DATA.md "Getting it off the node" (e411496); user-words PASS; closed.

### 2026-10-14 — #589 (P1): nodes keep their stormbootx stick current

- stormbootx's self-update is a signed file manifest (Ed25519 keys compiled in, verdict: never backwards, failed serials,
  update=off; *.new/*.prev + trial; local.conf kept): the Linux updater must share that code → filed stormbootx#151 (P1, proposed).
  #589 --after it; then image member + boot.d task (host /dev, /sys ro, vfat) at boot + daily, health.d status, stage check, docs.
  **10-15:** stormbootx#151 done (v0.29.0, golden-stormbootx-stick-6c4b7eb7a196, kind tree). Doing: member + 65-stormbootx-stick host task
  (wrapper: default route then daily), modules usb_storage/uas/vfat/nls, kernel reqs, SHIPS_WITH, stage checks; VM test; stage stormpump.
  status stays /run/stormbootx-stick/status.json (no health.d shape for a task yet).
  **10-15:** VM PASS 7818cfa (wrapper under golden busybox, modules-load check; dropped nfnetlink); golden-stormpump-9dc45d154cfb; `shipped`.

### 2026-10-14 — #582: Cilium Secret writers before the apiserver listens

- Writers moved after stormcert-renew (stormd starts in list order; a depends_on wait holds back later ones), depend on
  apiserver-listening (/usr/bin/sleep applet, ready_probe tcp 6443). flowsdn half = misattribution (storm-003101 = pvetest1 lines in
  pvetest2's journal section; pvetest2 console has none). #559 fix: stormcert.toml fastetcd-readyz → :2381 (client pair absent at
  stormd start). Checks: #119 renew after every mint, writers after renew + gated. **10-14:** VM PASS f61a3a0;
  golden-rustkube-apiserver-16c18c6f1122; `shipped`; master told.

### 2026-10-14 — #497 (P1): second-forge engine admin for stormcentral (tls_admin_*)

- Blocked: forge CA + CRL on the node = stormcert#118; tls_admin_names matches SAN DNS but forge client certs have no SAN
  (stormcert#117) → filed stormblock#453 (P1, match CN). #497 --after both. Then engine [management] config + stage check.
  **10-21:** stormcert#118 + stormblock#453 closed, but blocked again: engine has no TLS (#374 open; tls_admin_* needs tls_cert),
  stormblock bails at start on a missing configured file → filed stormblock#483 (P1, missing = not yet; CRL fails closed), forge CRL =
  stormcert#124. Then: [management] tls_admin_ca/crl = tier-0 forge-ca.crt/forge.crl, subjects [stormcentral], stage check (absent → starts).
  #497 --after #374, stormblock#483, stormcert#124 (needs this session's token).
  **11-06:** #483 + optional TLS done, so the config went in: 28ac260 tls_admin_ca/crl/subjects in the golden's toml, engine-tls.sh extended. VM PASS 28ac260 (ONLY=stormblock + user-words). 11-06: destructive-verb check, VM PASS d4146ad (CN stormcentral 404, another forge CN 401); stage stormblock requested; #497 --after stormcert#124, stormcentral#807. Live waits on stormcert#124 (CRL), stormcentral#807 (its cert). Adds 2 WARNs per boot until then (known lines, #545).

### 2026-10-14 — #578 (P0): kernel stage can't rebuild 7.2.8-200.fc44 (mirrors dropped it)

- Sources in order: kernel-rpms input ($STAGE_IN/kernel-rpms/<nvr>), mirrors, updates archive (--repofrompath), Koji signed/<keyid>;
  rpmkeys on all. ONLY=kernel-rpms stages the RPMs golden; harness check + KRPMS_KEEP. stormcentral#897 (register + input), #898
  (10-day policy, KEV exception; the 60 days are stormcentral's). Doing: VM run KERNEL=7.2.8-200.fc44 kernel-rpms+modules, then an
  offline second run from the kept golden.
  **10-14:** VM: archive (mirrors lack it) PASS, offline from kernel-rpms PASS, Koji forced PASS (short key id fixed); platform stage
  ENOSPC (intel/ copied then pruned) fixed e12f7fd; golden-modules/gpu/misc-55f580e5cf02 (7.2.8-200.fc44). **Closed 10-14.**

### 2026-10-14 — #587 (P0): 12.28 static-pod.sh `mkdir: not found` → no control plane (mine, #559)

- PID 1's root has busybox, no applet links. static-pod.sh: every tool via $bb. Harness: stormpump stage runs static-pod-placer +
  boot-ok tests with the golden's busybox and a PATH of only the golden's bin dirs (links resolved inside it), fails on
  "not found"; scripts cmp'd to the golden's copies. **10-14:** VM PASS a96d4c2 (PATH = busybox init modprobe). Golden blocked:
  stormpump main broken since 5cd960b (stormpump#161, P0 filed + proposed; failure #588). #587 --after it; then stage stormpump,
  negative control (d89245f's script must fail the harness), master.

### 2026-10-14 — #572 (P1): node apiservers accept stormcentral's forge-CA client certificate

- Authorization done now: 99-stormcentral-checks.yaml (ClusterRole = stormcentral's checks list on #76, bound to group
  stormcentral:checks) + stage check. Trust: rustkube takes one --client-ca-file bundle and waits for every --client-crl-file
  (absent = no start), and forge's CA is on a node only after a claim boot (/run/stormblock/forge, stormblock#381). Filed
  stormcert#118 (P1: agent keeps forge CA + CRL in tier-0, writes client-ca.crt + an always-present client.crl). Then: the agent
  process in the apiserver config + stormcert.toml, apiserver flags, stage check. #572 --after stormcert#118.
  **10-14:** RBAC VM PASS 8300945; parked after stormcert#118 (P1, proposed).
  **10-21:** stormcert#118 closed (forge-trust, ea7dab1). Done f8286e0: stormcert-forge-trust process (before apiserver, after init),
  apiserver --client-ca-file client-ca.crt --client-crl-file client.crl, stage check (no forge / seeded forge CA kept, not trusted),
  SECRETS/SECURITY. No node knows forge's CRL URL → filed stormcert#124 (P1: derive from the claim's url, kept in tier-0).
  **10-21:** VM stage PASS a864fda (+ guard: staged kube-apiserver knows --client-crl-file; rustkube has it since 10-09).
  Golden = next plain wave (stage key covers build-goldens). Left: #572 --after stormcert#124 (needs this session's own token).
  **11-06:** #572 --after stormcert#124 (own token). Then check --crl-url, stage; close on stormcentral's cert (stormcentral#807, #490) reading a node as stormcentral:checks.
  **11-06 later:** stormcert#124 closed: forge-trust derives the CRL URL, so no --crl-url; comment fixed. #572 --after #490, stormcentral#807.

### 2026-10-14 — #584 (P0): 3 power cuts inside boot-ok's 300 s → tries=0, nothing to boot (12.27 pve)

- Master: (1) loader boots the best pallet at 0 candidates = stormuefi#65 (P0, proposed); (2) boot-ok marks on engine health +
  apiserver answering (stormd health.d: namespace-default / kubelet pods, healthy|slow), 300 s engine health = fallback. b9bf54e;
  VM PASS (boot-ok 13 cases, ONLY=stormpump). stormcentral#515 (stage key ignores deploy/node) → recipe note 88e206b;
  golden-stormpump-ec92e3a5ee7f (also carries #559: pair with the 1b0d074fdf66 control-plane set). `shipped`; master told.

### 2026-10-14 — #579 (P0): 12.25 fastetcd crash-loop (no etcd peer pair)

- Mine (#327): cilium-secret writers ran /bin/sh; the apiserver golden has none → stormd's start failed, later processes (peer
  mint) never ran. a245904: stormcert-agent directly, last in the config, wait_for_files /pallets/cilium/usr; stage check: every
  stormd process's program in its golden. Master restaging for 12.26. #559 generator has the same /bin/sh issue (noted on #559).
  a5ae20a (--only-if-exists, stormcert 3a6fc7a), 753f2ee (writers before renew, #119); VM PASS 753f2ee; 12.26 = apiserver
  4c3d2e7b8b70; `shipped`. **Closed 10-14:** 12.27 on pvetest1 + pvetest2: fastetcd running, 33 started 0 failed.

### 2026-10-13 — #561 (P0): 12.21 hangs on the Dell before PID 1

- Diskless boot (no local drive taken): stormblock initramfs `mounts_from` returns no list without a slab → only root mounted, PID 1
  never up. Filed stormblock#427 (P0, approved); #561 --after it. Then initramfs + reinstall the Dell (master).
  **10-14:** 12.27 (stormblock#427's fix, blob-e3e43639060524be) passed a full install on the Dell; `shipped`.

### 2026-10-13 — #559 (P1): control plane as kubelet static pods

- Phases (issue): 1 kubelet first + manifest dir; 2 fastetcd static pod (startupProbe >= 10 min, :2381 livez/readyz); 3 stormcert
  mints; 4 apiserver/cm/scheduler; 5 remove units + stormd restarts (one release); 6 checks + live. Doing phase 1 now: kubelet without
  its ready_probe on the apiserver, --pod-manifest-path from a dir in the stormpump golden (empty), stage check.
  **10-13:** phase 1 VM PASS a64bfb0 (ready_probe gates only dependents: kubelet already starts first; comment fixed). Phase 2 drafted:
  deploy/static-pods/fastetcd.yaml (downward status.hostIP, startupProbe 60x10s :2381/livez, liveness/readiness :2381) +
  deploy/test/static-pods.sh; not installed until phase 5. Next: phase 3 (stormcert mints) and 4 (apiserver/cm/scheduler).
  cm/scheduler manifests drafted; docs/STATIC-PODS.md (apiserver golden split: stormcert pod = init (generated one-shots) +
  server + renew + cilium-secrets; kube-apiserver pod with an init wait). Next: the generator + those two manifests.
  **10-13:** generator gen-apiserver-pods.py in the apiserver build (41 one-shots, 4 writers, 7 tier-0 waits); VM PASS 3f9863c.
  Next: env.d overrides for static pods (#282 gap), then the switch (phase 5) + live (phase 6).
  **10-14 phase 5 design:** rkn 01b4c1c (#249) never runs a `stormpump://` image, so pods use `image: /pallets/<golden>` (own
  clone each). The kubelet exits if tier-0 creds are missing after 60 s, so the mints can't be a kubelet pod: stormcert stays a stormd
  unit (`stormcert`, apiserver golden, `/stormd --config /etc/stormd/stormcert.toml` = config minus `apiserver`; the old config stays
  so old stormpump + new goldens still work). Each of the 4 goldens generates etc/kubernetes/static/<pod>.json from its own stormd
  config + deploy/static-pods/<pod>.yaml (probes/volumes); env_default vars become @@VAR@@ + <pod>.env. The 4 specs keep their
  names (roles=, env.d, stormcluster#21) as busybox tasks (deploy/node/static-pod.sh): place the manifest in /run/kubernetes/manifests
  with env.d values, remove it on stop. Kubelet --pod-manifest-path /run/kubernetes/manifests. Report-only API probes in stormcert.toml.
  **10-14:** done in fc953f4 (+ 5823e5b: pod `etcd`, as kubeadm, so its mirror never collides with the `fastetcd` task's asset mirror;
  ce4c670 test fix). docs/STATIC-PODS.md. Filed rustkube-node#258 (P1: static pods get no mirror pod; the API shows only the tasks)
  and stormcentral#889 (P2: boot-phase apiserver_ready line gone). Doing: VM run tests + stage of the 6 goldens (tmp/559/sc2.log),
  then goldens (stormpump + fastetcd + rustkube-apiserver/-cm/-scheduler + rustkube-node, ship together), master for phase 6.
  **10-14:** VM PASS ce4c670 (6 goldens staged); goldens *-1b0d074fdf66 (stormcos@d89245f), stormpump superseded by ec92e3a5ee7f (#584);
  `shipped`; master told. Phase 6 (live, large-DB reboot, power cut) = master. rustkube-node#258 (mirror pods) P1.

### 2026-10-13 — #556: decided (owner: C, static pods) → #559

- Control plane (fastetcd, apiserver, cm, scheduler) → kubelet static pods (--pod-manifest-path exists; stormpump:// works, rkn#124);
  kubelet probes; stormd's stalled restarts removed in the same release. Phases on #559 (P1, queued). 10-min restart stays until then.

### 2026-10-13 — #529 (P2): stormcluster reads the kernel's module tables

- volume hostmods /usr/lib/kernel/lib/modules, mount at /usr/lib/modules ro in stormcluster (stormpump makes bind targets in
  service roots, as for /opt/rustkube-apiserver); stage check; root-writes skips paths inside [mounts] volumes.
  **10-13:** VM PASS 57364f3; golden-stormpump-68db82d2a675 (supersedes 123431d3e836); `shipped`; stormcluster#47 told.

### 2026-10-13 — #554 (P0): tlshd exec ENOENT on 12.18

- tlshd unit → /usr/bin/tlshd (ktls-utils' path; /usr/sbin is a link, cause of the runtime ENOENT unproven: stormpump#154), logs
  combined; deploy/test/bootd-exec.py (stage): every unit's program in its image. VM PASS f9e9664; goldens stormpump/fedora-base/
  fedora-123431d3e836 (also #547's one-sshd fix); #554 + #547 `shipped`; master told.

### 2026-10-13 — #547 (P1): two sshds raced for :22 on flowsdn

- 12.16-flowsdn 2nd boot (cold start): fedora (console-login) and the sshd unit started together; the unit's sshd failed at
  listen() (EADDRINUSE: both bound with SO_REUSEADDR, the other listened first) → console-login's unsupervised sshd won despite
  the STORMCOS_SSHD_UNIT guard. Fix: console-login starts no sshd (all stormpumps since 12.15 have the unit); checks; reporter
  quiet before its token exists (12.18 capture). Doing: VM run, goldens stormpump + fedora.
  **10-13 (12.19):** still 2 sshds on the 2nd boot, both flavors (holder 2740, unlogged by PID 1, just after rustkube-node starts):
  filed rustkube-node#249 (P1, kubelet re-starting stormpump:// asset pods?). Stopgap: sshd unit = sshd-unit.sh (waits while :22
  held, then execs sshd); holder report adds parent + cgroup.
  VM PASS d84be6d; golden-stormpump-ebd1562b0a50 (+ fedora-123431d3e836); #547 --after rustkube-node#249; master told.
  **Closed 10-13:** 12.21 PASS both pve VMs; :22 holder = PID 1's sshd unit (parent 1, cgroup w1048576-4); rkn#249 not reproduced.

### 2026-10-13 — #493 (P1): forge reads boot overrides from stormipmi

- STORMBLOCK_BOOT_OVERRIDE_URL=http://127.0.0.1:9097 in 00-stormblock (every SNO runs stormipmi); no token file (stormipmi writes
  open while api.tokenFile unset). Stage check, FORGE.md. forge.g16.lo (13.7) gets it on rebuild (#187).
  **10-13:** VM PASS 3d31e4a; golden-stormpump-497af02706f2 (supersedes e4f9ff2b6ab5); `shipped`.

### 2026-10-13 — #545 (P0): clean boot console — stormcos's lines

- 12.16 review: every line now has an issue; mine: #547-#551 (#543 shipped). Done in code: #549 UsePAM gone; #551 blacklist
  snd_hda_intel/snd_pcsp; #548 stormraid waits for its files (stormcluster/stormdrive = stormcentral#798, wait_for_files);
  #550 = stormblock#417 (default advertised_addr); #547: who holds :22 on flowsdn's 2nd boot unknown (not in the capture) →
  ssh-keys publishes `port-22-holder` (share pid) for the next install. #545 closes on 2 releases with 0 unexplained lines.
  **10-13:** VM PASS 012cdc6; goldens stormpump/fedora-base/fedora-e4f9ff2b6ab5; #549/#551/#545 shipped; #548 --after stormcentral#798,
  #550 --after stormblock#417; #547 waits for port-22-holder on the next flowsdn install.
  **10-14:** #550 closed: stormblock#417 (default-route address) in 12.27+, WARN absent on 12.27/12.29 pve consoles.

### 2026-10-13 — #458 (P0): API health — the last stormcos piece

- stormd#52, stormcentral#596, stormconsole#123 closed. Left: `[api_health] state_file = "/run/stormpump/health.d/<container>.json"`
  in the stage-built stormd configs (fastetcd, apiserver, cm, scheduler, rustkube-node; service stand-in too; stormcentral writes it
  for service goldens), and every stormd container binds /run/stormpump/health.d rw (volume sphealth). Stage check; API-HEALTH.md.
  **10-13:** VM PASS at 7be4c67 (19 units bind health.d; 5 state_files). Parked (master: #543 first); goldens staged with #543's.

### 2026-10-13 — #543 (P0): 12.16 regressions — cadvisor cgroup, console-tty1

- (1) cadvisor: host /sys/fs/cgroup ro (= #520; cadvisor c2e3c26 now refuses a non-cgroup2 /sys/fs/cgroup). (2) console-tty1..4
  Error after 1 restart on the pve VMs: VMs gone, reading kept logs (`stormcentral testhost logs`) for why. Then goldens, comment #543.
  **10-13:** pvetest1 12.16 apiserver: tty1 'failed while opening the terminal (errno 1)', tty2-4 fine → fedora unit's bare `tty`
  stole /dev/console = tty0 = tty1 on a VT console (pve: ttyS1 not registered). Fixed 6987181 (no tty), cadvisor 1a78e60, volume-dir
  check bc17d17 (76/76). VM PASS; golden-stormpump-4227eda0d330 (+ cp 14d6172b7007, rkn c6f01d65b9b7 reused); #520 closed; #543 and
  #458 `shipped`; stormpump#152 (P2, steal). Next: #192 ready_probe → :2381/readyz.

### 2026-10-10 — #519 (P1): NFSv4.1 client + RPC-over-TLS on the node

- nfsop csi-node (nextnfs-operator#17) mounts with mount(2), NFSv4.1, xprtsec=tls: no mount.nfs4 helper needed. Modules: fs/nfs,
  net/sunrpc, net/tls stay in the core image (modsplit moves only gpu/wireless). Doing: kernel-requirements (NFS_FS, NFS_V4,
  NFS_V4_1, SUNRPC, NET_HANDSHAKE, TLS); modules-load nfs nfsv4 tls; fedora-base + ktls-utils, /etc/tlshd.conf (truststore =
  node CA); boot.d `tlshd` (fed root, profile host, tier-0 ro); stage checks (modules core, stormpump, fedora-base). Live =
  nextnfs-operator#17's mount on a release.
  **10-10:** VM PASS (stormpump+fedora-base at 7c94429; modules gpu misc KERNEL=7.2.9 at 47ff74b: 16 options, nfsv4.ko has nfs41_;
  7.2 has no CONFIG_NFS_V4_1). Goldens stormpump/fedora-base/fedora-847c5ec22755; `shipped`; master (after 12.16) + nfsop#17 told.
  Release order (master, 10-10): 12.15 core (#470/#521/#523), 12.16 stormdrive (#369), 12.17 NFS client (#519). AI paused after
  tonight's 12.15 pve test until the owner resumes.

### 2026-10-10 — #369 (P0): stormdrive's CRDs + controller role, controller on

- Blocks stormdrive#85 (owner formats a NetApp drive with PI via Drive/DriveOperation). Doing: 82-stormdrive-crds.yaml =
  stormdrive deploy/crds.yaml @765be19 (v0.31.0, golden-stormdrive-fd0a54680e42; has `protection`) + addon label; 83-stormdrive.yaml
  = its stormdrive-controller ClusterRole + binding to kube-system/stormdrive (SA/token-review/storage-admin already in 88);
  storage-rbac.sh: controllers judged by their writes (stormdrive may delete Drives, its inventory); stage check; registry
  stormdrive `controller = true` + forced service golden. Live: a Drive per physical drive (master's install).
  **10-10:** VM PASS at 3690cf5; apiserver golden-rustkube-apiserver-17705e651217 (already staged at 3690cf5), registry
  controller = true, golden-stormdrive-ec71a1d8e945 (forced); `shipped`; master + stormdrive#85 told. Closes on a Drive per drive.
  Master: 12.15 = #470/#521/#523; this pair = 12.16 after 12.15 passes. A newer #421 apiserver from head → tell master which 12.16 takes.

### 2026-10-10 — #523 (P0, owner): liveness is Kubernetes', not stormd's

- Found: stormd retired [process.liveness] (stormd#48: parsed, logged, never acted on); the stormd input golden-stormd-845a567e9315
  (c495fd9) has it, so nothing kills fastetcd that way today. The control plane runs as stormd processes in PID 1's containers,
  not kubelet pods (their pods are PID 1's asset mirror), so no kubelet probe can apply. ready_probe gates dependents only, kills
  nothing. Doing: drop the 4 [process.liveness] blocks (fastetcd, apiserver, cm/scheduler, service_golden), stage check that no
  control-plane golden has liveness/liveness_probe; docs (BOOT-TIMING, README). Live: large-DB reboot = master's install.
  **10-10:** VM PASS at a42e7dd; goldens fastetcd/apiserver/cm/scheduler-ba9a638c5974 (2nd stage: stormcentral#549 flake);
  `shipped`; master told; #186/#192 commented (close on the live large-DB reboot).

### 2026-10-10 — #521 (P0, owner): ssh keys reach every node

- Found: (1) baked keys = stormcentral [build] node_ssh_keys via SSH_PUBKEY_FILE into fedora-base /root/.ssh — ok; (2) stormpump
  writes /state/config/ssh/authorized_keys whole per install-config: a new file without an old key drops it silently → stormpump
  issue; (3) sshd started once by console-login (`sshd -E`), nothing restarts it → gap.
- Doing: 20-fedora `sshd` spec (fed root, sshd -D -e, /state ro; restarted by PID 1); console-login skips its sshd when the spec
  says so (env STORMCOS_SSHD_UNIT=1; old stormpump + new fedora still gets one). Publisher: deploy/node/ssh-keys-report.sh (in
  stormpump, bound into a fed container) writes ConfigMap kube-system/ssh-keys-<node> (fingerprints per source, sshd :22 banner)
  with its own SA (98-ssh-keys.yaml, configmaps in kube-system) + sa-token mint. File stormpump (keys merge) + stormcos_qa (short
  check reads the ConfigMap). Stage check; docs.
  **10-10:** VM PASS at 4a3c31b (3 fixes of my own: parens, doc wording, Fedora's merged sbin); stormpump#151 done (in stormpump
  9877a97); goldens stormpump/fedora-base/fedora/rustkube-apiserver-5db0609b020d (supersede #470's stormpump/apiserver);
  `shipped`; master told; stormcos_qa#66 queued after. Closes on installs (pve, Dell, X9; reboot/update/keep-data).

### 2026-10-10 — #480, #483 (P0): build failures from 10-09

- #480 closed: platform stage had no stormd input (stormcentral#549, occurrence added); rustkube-node goldens fine since (885c18965611).
- #483 (5c4349d): bastion stage "no control plane" = pre-#269; PROFILE=bastion is now refused. Doing: issue's command at head with
  the bastion stage replaced by its refusal (tmp/sc483.log); close on PASS.
  **Closed 10-10:** PASS at 9b2c293.

### 2026-10-10 — #491 (P0): build failure at d136db1 — closed

- #488 StorageClass check opened manifests.d's /pallets links; fixed 8ac599f; PASS at 59e3940 (ONLY="fastetcd rustkube-apiserver").

### 2026-10-10 — #496 (P0): build failure at 9e44e16 — closed

- #270 check didn't know the peer mint (#350); fixed bce91ce; issue's command PASS at 59e3940 (25 one-shots, :2380 mTLS).

### 2026-10-10 — #499 (P0): build failure at 11499b4 — closed

- stormraid check matched --scan/--recovery in the script's comments; fixed bfc123b; PASS both editions at faca537, 259ef33.

### 2026-10-10 — #501 (P0): build failure at bfc123b — closed

- `listing | grep -q` SIGPIPE under pipefail (boot-ok "missing"); fixed 22b04aa; ONLY=stormpump both editions PASS at faca537/259ef33.

### 2026-10-10 — #502 (P0): build failure, my #208 run

- 034487b: ONLY named stormupdate, a service golden (stormcentral's), so the stage had no source: bare `cd: …/no-source/stormupdate`.
  #208 later passed with the blanks only. Fix: service_golden refuses with the reason. Verify: the issue's command with
  ONLY="stormpump rustkube-apiserver stormupdate-data stormupdate-logs" passes, and ONLY=stormupdate prints the reason.
  **Closed 10-10:** VM PASS at 259ef33 (both halves).

### 2026-10-10 — #470 (P0, owner): the real read-only root

- Master: network agents get their own writable mounts (/etc/cni/net.d, /var/lib/flowsdn, cilium state; /opt/cni/bin = cni-bin),
  apiserver's network links gated inside the network golden, `ro` back on the cmdline, a check (both flavors) that fails on a
  root write; stormcos_qa#60 (root check) → P0. Doing: inventory hostPath writers (manifests + network goldens + boot.d).
  **10-10:** faa340e: cni-netd (/etc/cni/net.d) + flowsdn-state (/var/lib/flowsdn, flowsdn) blanks on system1, every mount point
  made, links via /pallets/cilium/usr/.. and /pallets/flowsdn/manifests/.., cmdline ro, deploy/test/root-writes.sh (+ stage).
  1st VM run: the check missed the /data,/logs,/pallets links (5bde0a8). stormcos_qa#60 P0 proposed. Doing: VM run (tmp/sc470b.log)
  both flavors; then stage stormpump, apiserver, cni-netd, flowsdn-state → master as one set (+ initramfs >= 9765d1e).
  **10-10:** VM PASS at faca537 (both flavors; 2nd run's own assertion fixed); goldens stormpump/apiserver/cni-netd/flowsdn-state
  -8bc3fdde212b (+ fedora-base 54308f1d40ab, fedora 2ae92ec573dc, initramfs >= 9765d1e); `shipped`; master told. Closes on install.
- #510 (build failure, my #495 run at a765f7e: over-broad check, fixed a662f6a; check gone in 3ca1af8): same VM run verifies
  ONLY=cni-bin at head; **closed 10-10** (PASS at faca537).

### 2026-10-10 — #143 (P1): cadvisor TLS + auth — waiting on the owner

- Route gone (f1e11c9); stormcentral#431 (health_scheme) and cadvisor#4 closed. cadvisor's auth is a static token file, but
  the apiserver scrapes every node (rustkube#89 --cadvisor-*), the test Job (cadvisor#19) and routes are off-node. Asked:
  (A) TokenReview+SAR in cadvisor, SA tokens (rec., #241's rule) / (B) per-node token / (C) cluster-wide token. Nothing built.
  **10-13:** owner chose (A). Filed cadvisor#27 (P1, review auth); #143 --after it; stormcos half listed on #143.

### 2026-10-10 — #218 (P3): tty1–tty4, owner chose (A)

- console-vt (fedora golden): banner from /run/stormpump/issue + "use :9094 or sc"; break-glass = serial's autologin shell.
  20-fedora: console-tty1..4 (tty ttyN, spissue ro). Test console-vt.sh, stage check, BOOT.md. Doing: VM stage stormpump +
  console-vt test; **10-10:** VM PASS; golden-stormpump/fedora-97cea6f80bae (together); `shipped`.
  **Then (master):** banner only; the shell gate (kept config + debug mode, serial too) = #513. fedora-97cea6f80bae void (no
  console-vt: it is in fedora-base; fedora's key ignored its base, fixed 98e3bd5). Goldens: fedora-base-54308f1d40ab,
  fedora-2ae92ec573dc, stormpump-97cea6f80bae.

### 2026-10-10 — test/performance crawl since 10-08 22:15Z

- 21 new samples (Dell 11.99–12.07, pvetest1 12.03–12.09, pvetest2 12.03–12.11-flowsdn), test runs, CI. Nothing new filed:
  every failure has an open issue. Comments: stormblock#339 (pvetest1 12.07 first-boot root ready +8/+23/+88 s, same
  release), rustkube-node#190 (Dell warm VM guest-up 24.5 → 35 s, pvetest1 recovered), #500 (pvetest2 12.09-flowsdn pods
  never all ready; 12.11-flowsdn passed). Tracked: 12.07 not-all-ready (Dell, pvetest1) = #488/stormcos-cilium#29;
  stormvm never ready = stormvm#84; qa root check = stormcos_qa#60; idna push = stormcentral#657; client pair =
  stormcentral#464; pvetest2 registry 60 s = stormblock-registry#118; EBUSY unmount = stormpump#140; blades = stormcentral#476;
  server8 in the UEFI shell = stormcentral#459/#550; nana CI = nana#93/stormcentral#422. Dell first boot 224–265 s and
  pvetest1/pvetest2 apiserver spreads (44–127 s within one release) = noise; Dell stress 25–39× since 12.03 (first measured).

### 2026-10-10 — #495 (P2): standard CNI plugins for NADs

- cni-plugins member (upstream v1.9.1 static tgz pinned, members/cni-plugins.sh), golden 128M ro at /p/cni-plugins, boot.d
  15-cni-plugins copies into /opt/cni/bin every boot, image.toml + mount, registered special. **10-10:** VM PASS (18 static);
  golden-cni-plugins/stormpump-dcb29b47e3e8; `shipped`.
  **Reworked (master):** no boot copy; the plugins are in the cni-bin golden itself (one traced volume). cni-plugins member,
  boot task, mount and registry entry removed. Doing: VM ONLY=cni-bin stage; cni-bin golden; stormpump golden (boot task gone).

### 2026-10-10 — #364 (P2): minismbd in the image

- Members + mounts, unit (/var/lib/minismbd on its data), start roles=sno (every SNO is the bastion, #269), stage check, docs.
  **10-10:** VM PASS; stormpump/minismbd-data/-logs-ec86d3a3c798, minismbd-88b6642a97de (forced: config); `shipped`.

### 2026-10-10 — #381 (P1): boot-ok vs a dropped stormuefi.pallet=

- #259 took the line to 169 B (risk gone). Guards: boot-ok logs ERROR for no pallet with a newer loader or >= 1990 B; cmdline-fits
  margin 140 B; boot-ok test 8 cases. **10-10:** VM PASS; stormpump key now covers deploy/node/*.sh (cf5f6c8);
  golden-stormpump-e516ec49bcdf (supersedes d1fc2c337339); `shipped`.

### 2026-10-10 — #346 (P1): stormoptions on the control plane

- Members + mounts, unit, roles=sno,master, 98-stormoptions.yaml (SA + installer role, escalate/bind), token mint, checks,
  docs. **10-10:** VM PASS; goldens stormpump/apiserver/stormoptions-data/-logs-d1fc2c337339, stormoptions-107aaa76fb92;
  registry token_file set; `shipped`.

### 2026-10-10 — #90 (P1): the bastion role

- Settled by #269 (every SNO starts stormipmi, is a forge); BASTION.md rewritten; Machines page = stormconsole#31 (closed).
  Live bastion = #273 / stormcentral#646 (server8). #90 --after them.

### 2026-10-09 — #208 (P1): stormupdate on every node

- Redone on main (wip branch was cmdline-based): members + mounts, unit (sturel, stormcertdata, sbrun, stureq, stup /p rshared,
  studev), start everywhere, 99-stormupdate.yaml (SA + CRD/RBAC verbatim @8e4bd0a + releases role), sa-token mint, storage-rbac
  exception, registry goldens/placement/token. **10-10:** VM PASS; stormpump/apiserver-c581f0ec71b3, stormupdate-220edf04950d;
  `shipped`. Release verbs = stormupdate#12. Also #293's wrapper fix (no cat, 98f7cc8) is in that stormpump.

### 2026-10-09 — #500 (P0): 12.08 regressions from #470

- install-cni can't write /etc/cni/net.d (+ /var/lib/flowsdn) on the ro root; empty optional /p/cilium (pre-made by #470)
  resolves the apiserver's cilium links on flowsdn. Fix now: cmdline rw, pre-make only required mount points, stage check.
  **10-09:** VM PASS (63 required, 4 optional left out); golden-stormpump-6649c5492f06 (#457) for 12.09; `shipped`. ro = #470.

### 2026-10-09 — #293 (P0): stormraid on every node

- #259 closed, so the member fits. Done: image member + slab golden + mount stormraid:/p/stormraid, 60-stormraid host task,
  deploy/node/stormraid.sh (daemon --kube, node from kernel hostname, loopback apiserver, tier-0 token, sysfs scan), stage
  check. **10-09:** VM PASS; golden-stormpump-6649c5492f06 + stormraid 219da9219d48 in 12.09; `shipped`.

### 2026-10-09 — #371 (P2): stormd APIs over TLS

- #200's rule (no blind window): the readers first. Minted stormcert-serving-stormd (one pair per node) + stage check. Filed
  stormconsole#130 (fleet TLS + pair), stormd#59 (client_ca_file list: node CA + forge CA), stormcentral#670 (stormd_config
  switch + its reads with the forge cert; after stormd#59, stormblock#381). Then stormcos: [api] tls/client_ca in the
  control-plane goldens, ironprom stormd jobs https + pair, console [fleet] config, SECURITY rows. #371 queued.

### 2026-10-09 — #350 (P2): fastetcd peer TLS

- stormcert-agent peer (stormcert#70) → stormcert-peer-etcd mint; fastetcd https peer URLs + 4 --peer-* flags; stage checks
  (argv, live :2380, pair EKUs/SANs); SECURITY.md. **Closed 10-09:** VM PASS; fastetcd/apiserver-f8d8aede1b18, registry
  stormcluster [etcd] peer_scheme = "https", golden-stormcluster-75fe123c5ef2 — ship together (master told).

### 2026-10-09 — #327 (P2): Cilium listeners

- Step 5 done (#482). Firewall decided (stormcos-cilium#22: stormcos nft table). Done now: mints hubble-server (wildcard),
  hubble-metrics, cilium-operator-metrics, hubble-relay client + stage check; ironprom jobs mTLS. Filed stormcert#89 (k8s-secret
  writer + renew hook), stormpump#147 (nft.d with $NODE_NETWORK). After them: one-shots writing the 4 Secrets (SA + Role),
  75-hubble-relay client TLS, nft.d/10-node-ports.nft, stage checks.
  **10-09:** stage PASS; golden-rustkube-apiserver-cc4de83055d1 (#421); #327 --after stormcert#89, stormpump#147.
  **10-13:** stormcert#89 done; stormpump#147 superseded by #558 (eBPF firewall, owner) → 4240/9964 move there. Doing: 4 k8s-secret
  one-shots (cilium-gated) + cilium-certs SA/Role (59-cilium-certs.yaml), stage checks, apiserver golden.
  VM PASS 1b1c1bd; golden-rustkube-apiserver-7ea8cd8b13e4 (supersedes 14d6172b7007); `shipped`; firewall noted on #558.

### 2026-10-09 — #271 (P2): forge peer for node registries — owner chose (A)

- Credential per the CSR rule (node's forge-CA cert, not pullSecret). Filed stormblock-registry#117 (client-cert peers, forge
  grants nodes), storminstall#19 (forge.url), stormpump#146 (replication.json every boot). stormcos after them + stormpump#98:
  registry unit binds /state/config/registry + identity ro, SBREGISTRY_REPLICATION_FILE, stage check. #271 queued.

### 2026-10-09 — #276 (P2): optional kernel images — owner chose (A), only when asked

- stormcos-manifest [kernel] optional (gpu|misc, golden(), mount()) + test, example config, docs (7238040; VM build/test/clippy
  PASS). Filed stormblock#383 (pull from forge), stormpump#145 (mount, after #383), stormcluster#47 (offer + ask). #276 --after
  them; laptop image waits for a laptop edition; flow-over compare waits on stormcentral#363.

### 2026-10-09 — #241 (P2): no shared engine token — owner chose (A)

- Filed stormblock#382 (SA bearer for ordinary verbs; destructive reviewed with a verb only storage-admin holds),
  vmimages-operator#47 (cross-node with its SA bearer); stormcentral#133 told (Job SA + storage-user). stormcos: storage-user
  ClusterRole, 98-vmimages.yaml (SA + least role + lease + storage-user binding), vmimages.token mint, checks, SECURITY.md.
  **10-09:** VM PASS; golden-rustkube-apiserver-3c359f78ded4 (#421); #241 --after stormblock#382, vco#47. Registry tokenFile = #76.

### 2026-10-09 — #269 (P2): bastion — owner chose (A), every SNO starts stormipmi

- PROFILE=bastion refused; its 30-kube taint/label and 40-services start set dropped; `start stormipmi roles=sno` in the sno set;
  stage check; docs. **Closed 10-09:** VM PASS (refused + stage + check-boot-starts); golden-stormpump-652a2a65efb7 (#457);
  stormcentral#112 told obsolete.

### 2026-10-09 — #249 (P2): multi-NIC — owner approved 1a/2 yes/3 yes

- Shipped: 97-network-attachment-crd.yaml (NPWG v1.7.7 verbatim) + stage check + CLUSTER.md (d-commit). Filed P2: rustkube-node#233
  (CNI per NAD, network-status), stormvm#85 (NIC per multus network), network-operator#32 (VLAN CR → NADs, ns default; #248),
  flowsdn#371 (network-status). **10-09:** stage PASS; golden-rustkube-apiserver-3fe1fa1fc324 (#421); #249 --after rkn#233/stormvm#85/no#32; #248 --after
  network-operator#32.

### 2026-10-09 — #245 (P2): network type per node

- Owner: flowsdn working first (flowsdn#291/#292 open), then the switch. Filed + queued after them: stormpump#143 (networkType →
  [network] type + NETWORK_TYPE in env.d), rustkube#265 (repeatable --manifest-dir), stormcentral#656 (one release, type as test
  mode); stormcluster#33 exists. NETWORK-TYPE.md updated. stormcos after: edition filter off, apiserver argv per type.

### 2026-10-09 — #228 (P2): desktop tabs on the VGA console

- Owner's layout: tty5 COSMIC, tty6 ReactOS (VMs full-screen). Filed stormrfb#25 (stormrfb-vt viewer: vnc.sock → KMS, evdev,
  VT_PROCESS), vmcloud-image-operator#46 (fedora-cosmic, reactos goldens); stormpump#87 (VT layout) open. stormcos after them:
  viewer member + tty5/tty6 tasks + VMs + per-node switch (off by default). #228 --after the three.

### 2026-10-09 — #488 (P0): 12.05+/12.06 regression after #259

- Dell 12.06: (1) cilium-operator: mount fine (engine mounted_at /p/operator-generic), rustkube-node maps pallet→volume from
  rd.stormblock.mount= on /proc/cmdline → rustkube-node#231 (P0). (2) claims: rustkube-node 4dee10f (#71) refuses the class's
  kind/fsType → stormcos 023d79a drops them (+ stage check, running), rustkube-node#232 (P0, immutable classes). **10-09:** stage PASS;
  golden-rustkube-apiserver-121abf323c5a (#421). #488 --after rustkube-node#231/#232; master told.
  **10-09 later:** rkn#231/#232 done (golden-rustkube-node-9b876df216c9); 12.07 rollout stall → stormcos-cilium#29 (8a0dfd9,
  maxSurge 0) copied; VM PASS; golden-rustkube-apiserver-62b2d71594ee (#421); `shipped` (12.08).

### 2026-10-09 — #44: reinstall keeps node identity

- Recorded pvetest2 18:23Z (tmp/identity44-pvetest2.json, 0600; CA 70:40:F9…EE:3C, token valid 24 h). Asked master-a2 for an
  ordinary install over it (not a wipe). Then `deploy/test/identity-survives.sh compare 192.168.31.173 tmp/identity44-pvetest2.json`, close.
  **10-09 later:** that install filled the 28 GB data half (flow-over "destination slab is full" → ENOSPC → ext4 ro → fastetcd
  down), stormblock#172. Master's plan: pvetest2 gets 96 GB; fresh 12.03-flowsdn, master tells me → `record` again → keep-data
  install of 12.07-flowsdn (with #172, rustkube-node#231/#232) → `compare`. The old record is void.
  **10-10:** recorded on pvetest2 12.13-flowsdn (96 GB) 14:29Z (tmp/identity44-pvetest2.json; CA B2:AC:FC…EB:48);
  master-a2 reinstalls 12.13-flowsdn keep-data, then `compare` before 10-11 14:29Z (token 24 h).
  **Closed 10-10:** compare PASS 15:01Z (CA, token, control); warm probes slow (kept DS pods' status 13:03 = pre-reinstall) → master files.

### 2026-10-09 — #64 (P2): metrics at every level

- Every level serves (stormdrive#18, stormvm#48 closed); ironprom still not on the node: stormcentral#90 (register it,
  P1, proposed) then stormcos members + unit; check run as an install check = stormcentral#87. Done now: #367 (stormlb
  :9104 job + check row + README/METRICS). #64 --after stormcentral#90, #87, cadvisor#3, stormconsole#41.
  **10-09:** Dell 12.06 measured (ironprom + check-metrics): 6 missing, each named on #64; #367 closed. Found stormconsole#128
  (P1: logs.redb ENOSPC on the 64M data volume, poisoned → filtered log reads fail).

### 2026-10-09 — #273 (P1): prototype forge on server8

- stormblock#287 (forge default on) and stormblock-registry#70 closed; stormcentral#416 closed with part 1 only. Filed
  stormcentral#646 (P1: --forge on builds/compose/boothost, boot a machine from server8, measure) after stormblock#379.
  stormcos builds nothing; #273 --after stormcentral#646, stormblock#379. Server8 health (11.91 failed) = master's.

### 2026-10-09 — #482 (P1): copy stormcos-cilium@44f0084's render

- Five files verbatim (mask 23, l2 + leases rule, operator storage toleration; also #10's TLS listeners: Cilium's
  certloader waits for the missing Secrets (v1.20.2 registry.go/FutureWatchedServerConfig), so only operator/Hubble metrics
  and hubble-relay go dark until #327). Operator exception dropped; stage check; docs. **Closed 10-09:** sc-build PASS
  (567 s); golden-rustkube-apiserver-0f20241427a9 (#421).

### 2026-10-09 — #486 (P0): node enrolment client with forge

- Owner (stormcentral#416): k8s CSR (storm.io/forge-node) on forge's apiserver, forge approves, rotation, first node is its
  own forge. Existing: stormcert#78 (forge side), sc#23, rustkube CSRs. Filed P0: stormcert#79 (stormcert-agent forge-enroll,
  the client), stormblock#381 (forge's CA/URL/bootstrap token in /run/stormblock/forge at boot). docs/ENROLLMENT.md.
  stormcos after them: the client's unit (system-data identity/ rw, /run/stormblock/forge ro), status → metrics, stage check.

### 2026-10-09 — #470 (P1): read-only root — owner chose (A), ext4 ro

- /init mounts ext4 rw whatever the line says and writes /sysroot/etc/{hostname,resolv.conf} + mkdir mount points.
  stormcos: cmdline rw→ro, golden makes every [mounts] mount point, /etc/resolv.conf→/run/resolv.conf,
  /etc/hostname→/run/hostname; stage check (+ busybox cp-through-link probe for pairing). Filed stormblock#380 (honour ro,
  write /run), stormcos_qa#60 (root check: ublkb*, ro). Doing: stage stormpump, golden; #470 --after #380/#60; live = install.
  **Paused 10-09 for P0 #486.** Stage PASS but busybox cp does not write through the dangling link → links held back
  (commented out + check they are absent) until stormblock#380; then links + a pairing note (initramfs >= #380) + golden.
  **10-09:** #380 done (9765d1e); links back (5c4a653), VM PASS; golden-stormpump-57b2ed58c41c + initramfs
  blob-47da367e11accff3 — ship together; `shipped`; master told.

### 2026-10-09 — #200 (P1): console :9094 closed — owner chose (A), both halves together

- Pieces filed + P1 + proposed: stormconsole#127 (auth_token_file list, any admits), stormpump#142 (apiToken bare at
  /state/config/console/admin.token), stormcentral#291 (test installs carry an apiToken it keeps; logs read through it).
  Then stormcos: console unit binds /state/config/console ro, registry auth_token_file = [minted, install], goldens,
  install check 401 anon / 200 each token, SECURITY.md. #200 --after the three.
  **Re-scoped 10-09 (master, CSR enrolment):** no install-config token. stormconsole#127 = accept forge-CA client certs mapped
  to roles; stormpump#142 closed; stormcentral#291 reads logs with its enrolled cert; forge CA at boot = stormblock#381. #200
  --after stormconsole#127, stormblock#381, stormcentral#291.

  **10-13:** blockers closed, but #291's reader needs stormcentral's own forge-CA client cert, which nothing issues: filed
  stormcentral#807 (P1, --after stormcert#78); #200 --after #807 (no blind window). Plan for after: serving pair, /run/stormblock/forge ro,
  registry [api], https health probe + router backend, checks.
### 2026-10-09 — #458 (P0): API health declarations in the images

- stormd#49 + stormpump#127 done. stormcos: PID 1 `api` lines in 00-stormblock (volumes) and 10-registry (catalog);
  [[process.api]] in fastetcd (readyz, mTLS), apiserver (namespace-default, node-admin token), stormcert (readyz),
  cm/scheduler (healthz), kubelet (pods); store/engine never restarted, others 600 s. Stage checks; API-HEALTH.md.
  Doing: stage ONLY="stormpump fastetcd rustkube-*" on a VM, goldens. Left: health.d bind once stormd#52 (state_file);
  containers' history needs system-data in them (#456); service goldens = stormcentral#596; console = stormconsole#123.
  **10-09:** stage PASS on a VM (772 s); goldens stormpump/fastetcd-78c2b9ad9201 (#457/#420), rustkube-{apiserver,cm,scheduler}
  -1e9fe0f8c0f6, rustkube-node-3413c7a7330d. #458 --after stormd#52, stormcentral#596, stormconsole#123.

### 2026-10-09 — #76 (P1): control plane off anonymous, step 2

- Step 1 in since 81f5a10 (cm/scheduler/kubelet client pairs, --client-ca-file). Callers still anonymous (registry export
  10-09): stormlb, vmimages, stormipmi, stormoptions (no token), stormpanel (node-admin, path hardcoded), stormconsole
  (no [kubernetes] token; role list = stormconsole#78), stormcentral's checks (stormcentral#252). Doing: SA + least RBAC
  per #203 for each (97-node-identities.yaml), sa-token mints, stage check, registry token_file per component; file
  stormpanel (token path). `--dev-anonymous-admin` off on sno/bastion only once console + stormcentral checks have theirs.
  **Paused 10-09 for P0 #458** (nothing changed in code yet; RBAC per consumer being read from their repos into
  tmp/rbac76.md).

### 2026-10-09 — open-issue validation pass (234 issues)

- Closed 26: build failures #356 #393 #394 #450–#452 #463 #464 #466 #471–#473 (later runs/goldens passed; stormd-input
  flake = stormcentral#549); published in 11.88: #122 #130 #135 #146 #171 #145 #261 #278 #283; #52 (builds on VMs),
  #376 (decided, registered), #378 (stormraid v0.16.0 CRDs shipped); #375 obsolete; #302 dup of #369.
- Priorities set on 15 unprioritised; #387 needs-owner. Comments: #303 (crds/ not copied), #468 (kernel has no Koji
  fallback), #469, #374, #326, #191 (fix not in 11.88), #273, #82, #187, #396, #456. Release requests left to the train.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — consistency pass #3 (#65)

- 507 docs / 72 repos changed since 10-02 (nana-* excluded), 7 read-only audits (notes tmp/c65c, filer issues.py,
  filed.json). Filed 51 + 2 comments, all prioritised; summary on #65. P1: stormpump#138 (system-data path: no boot
  recorded), stormlb#30 (9103/9104 clash with sectionsystems/stormblock-csi). Ours: #479 (P2: API-HEALTH console
  route 404s, CLUSTER env.d unbuilt, SECURITY/METRICS/FORGE/INSTALL-CONFIG statuses). #219 premise comment.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — test/performance crawl since 10-07 22:15Z

- New samples: pvetest1 11.95 (faster than 11.93 everywhere: apiserver 170→48 s); Dell 11.95/11.96/11.97, all diskless from forge
  (11.96 +20% apiserver over 11.95 = owner's disk erase between them) → numbers on stormblock#344, not filed. Dell 11.98 (20:56Z) and
  pvetest1's 10-07 night installs: engine lock stall (volume manager HELD, GET volumes 10–737 s, liveness restarts) = stormblock#364.
  Test runs: flowsdn node-service-dns/-programmed = flowsdn#292; registry medium flakes fixed by its session (dba4837, c63cae1);
  stormblock E0597 = #357 (closed); "registry did not list it" = stormcentral#512; dev build 255 = stormcentral#526; rkn medium no log
  = stormcentral#438. CI: none since 10-07 20:59Z (nana#146). Nothing new filed.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — #259 (P0) phase 2: mounts off the cmdline

- stormcentral#496 closed (44d422c: compose refuses an initramfs < ef4c376 without a list; cmdline_for leaves a list-less
  line alone). image.toml [mounts] list (65), cmdline 2034 -> 169 B; build-goldens writes the file from it, stormpump key
  includes it; cmdline-fits/check-boot-starts/stage check read it. Verify: stage stormpump + cmdline-fits; golden; tell
  master (initramfs >= ef4c376, blob-80a02048013b8a4b or later). Unblocks #208/#293/#346/#364/#390/#227.
  **Done 10-09:** sc-build PASS on a VM (cilium 65 / flowsdn 63 mounts from the file, line none); golden-stormpump-
  c74541a546ea (#457); master told (pair initramfs >= ef4c376); stormcentral#515 → P1; `shipped`.
  **Closed 10-09:** 12.07 on the Dell boots with no list on the line; all volumes mounted, operator from /p/operator-generic.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — #77: storage profile retired

- Storage is a day-2 role on the normal image (stormcluster#25); no release ever used image-storage.toml. Removed
  PROFILE=storage (refused with the reason), its branches, image-storage.toml, the tests' loops over it, docs. Verify:
  stage ONLY=stormpump + PROFILE=storage refused + slab-fits/pallet-label/user-words. **Closed 10-09** (5c4349d, 988adfa:
  bastion checks stale since #282 fixed).

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — #62: one component, one golden

- Owner 10-01: no universal break-out. fedora CLIs done (32fcdb4); no -bin needed. Duplicate binaries goldens of rustkube,
  stormcert, rustkube-node (unused; rustkube-node shares a name with its staged golden) = stormcentral#626 (P1). --after it.

  **Closed 10-13:** stormcentral#626 done (rustkube/stormcert/rustkube-node special, no binaries goldens); registry checked; image.toml cni-bin comments fixed (3e28f88).
### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — #60: node login sc, proof only

- Code shipped since 11.44 (sc.sh + check-sc-login.sh, stormcert-data ro, node-admin after sa). stormcentral#73 closed (no
  ssh). Filed stormcos_qa#59 (P2): tier-0 token+CA reach the apiserver, sc get nodes Ready. #60 --after it.

  **Closed 10-13:** stormcos_qa#59 live PASS on C2NR0Q2 (7d275cbe03, the node Ready); check-sc-login PASS at b3d6e7f.
### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-09 — #329 (P1): max-pods 250

- kubelet --max-pods 250 (rustkube-node#165 in its golden) + stage check. Pod range /24 → /23 is stormcos-cilium's
  values.yaml (50-cilium-config.yaml is rendered there): stormcos-cilium#25 (P1). **Done 10-09:** stage PASS; golden-rustkube-node-0c8d465503ed
  (#424); `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #465 (P1): kernel goldens' firmware from signed packages

- Fetch linux-firmware + its resolved requires + iwlwifi-*-firmware for the kernel's release, rpmkeys with its key,
  extract into the kernel tree, .fedora-packages.tsv; FWSRC = $MODROOT/usr/lib/firmware, staged never the host's.
  Stage check: tsv, signed, tigon/bnx2x. **Closed 10-08:** PASS at 391df54 on 7.2.9-200.fc44 (32 pkgs; core fw 63M after moving
  qcom/mellanox/intel non-NIC to misc/gpu). Kernel restage = stormcentral/master's bump (7.2.8 off the mirrors).

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #461 (P2): kernel crash records

- stormcos: kernel-requirements (PSTORE, EFI_VARS_PSTORE, KEXEC_FILE, CRASH_DUMP, PROC_VMCORE), efi_pstore in
  modules-load.d + stage check, SYSTEM-DATA.md crash row. Collection on next boot + opt-in kdump = stormpump (filing).
  crashkernel= for opt-in vmcore needs cmdline room (#259). **Closed 10-08:** "all 11 required options present" on
  7.2.9-200.fc44 (7.2.8 off the mirrors), ONLY=stormpump PASS. stormpump#128 for the rest. Found #465 (P1): kernel
  goldens on build VMs ship no firmware (host /usr/lib/firmware absent).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #459 (P0): blank templates to 16 TiB in the image

- Blocked: stormblock's image build reserves each golden's full size in slots (volume/disk.rs ~965); ladder ≈ 21.3 TiB.
  Filed stormblock#362 (P0, thin placement of blanks). Then: build-goldens ladder 1M..16T, image.toml data_slab entries,
  SBREGISTRY_PVC_SIZES, slab-fits.sh by allocated size, stage check (formatter must be in-core/lazy), STORAGE.md. --after #362.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #458 (P0): API health at the OS level

- Filed + queued: stormd#49 (P0, probes/states/history/opt-in restart), stormpump#127 (P0, node services + summary, after
  stormd#49), stormcentral#596 (P1, registry + runs), stormconsole#123 (P1, node view). docs/API-HEALTH.md: the shape and
  each service's draft probe/budget. stormcos then writes the declarations into the goldens/units. #458 --after stormd#49,
  stormpump#127.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #456 (P0): app-system-data

- Owner: config + install/boot/drive history + assets + kernel logs in a kept data-half volume; no config on the cmdline.
  Children (P0, filed by master): stormblock#355 (create/mount system-data, install/boot records), stormpump#122 (boot
  timeline, kernel log), stormdrive#64 (drive history, assets); stormcos#259 (mounts off the cmdline, after
  stormcentral#496, in progress). docs/SYSTEM-DATA.md written. stormcos then: mount system-data into the writers'
  units once #355 names the path. #456 --after them.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #447 (P0): every member built from source

- Owner 10-08 (corrected): NOT from source. Each member: own registry entry + own script (deploy/members/<name>.sh) +
  a recorded source: Fedora package (NVR, Koji id, sig key, sha256) | upstream release (tag, commit, asset URL, sha256,
  notes) | our commit; plus the release it passed in. qemu from Fedora RPMs matching the kernel's Fedora release.
- Done: cloud-hypervisor (v53.0 static asset, sha 448af3d4, member script, stage check); cni-bin is a blank, staged as
  golden-cni-bin-8bfcbd796885. qemu/chv moved out of the stormd block.
- **10-08:** qemu traced (83 signed F44 packages, share/qemu-rpms.tsv), goldens qemu/cloud-hypervisor-32de37841d23 (#454,
  #455); image pins carry upstream=/commit=/built-by=/notes= (image-pins.sh). Asked stormcentral#570: gate reading image
  records + registry kinds. #570 closed unanswered -> stormcentral#579 (P0). Registered qemu, cloud-hypervisor, cni-bin
  (special, repo stormcos); upstream-watch.sh added. #447 --after #579 (image members' gate + kind).
- **Closed 10-09:** gate shows golden-qemu-e9a6af47dc30 (83 fedora origins), golden-cloud-hypervisor-df7cedd36a08 (upstream),
  golden-cni-bin-8bfcbd796885 and the 4 image pins traced. stormcentral#613 (Bodhi timeout fails unrelated stages) filed.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #187: the new forge — blockers re-listed

- Storage settled (owner 10-07, stormraid#18): pve's 4 × 10 TB SAS passed through, stormraid p=1 under stormblock (#238
  closed). FORGE.md updated; title fixed. #187 --after stormcentral#416, stormraid#45, stormraid#42, #293, stormcentral#225.
  VM, pve drive release, rebuild, cutover = master/stormcentral.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #69: stormrdp shipped; #36 rerun failed blind

- #69: blockers closed (stormcentral#86, #114). golden-stormrdp-45ef3e54f175 has the tier-0 config (sha 08e2f2fb = registry);
  11.95 carries 078d7797707e (old /var/lib/stormrdp paths: cluster login fails). Up on pvetest1 (:3389/:8443, stormd ok).
  `shipped` against 45ef3e54f175 (#340); master told.
- #36: rustkube-node medium on pvetest1 (17983aa5e3): claims 1Mi–4Gi made/bound/reclaimed, test exit 1 after 27 min, Job
  retried; runner kept no log -> stormcentral#438 raised to P1. #36 --after #438, #537.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-08 — #182: ip=dhcp and a static boot NIC

- stormblock#229 done (initramfs applies a declared static [network] before DHCP, golden-stormblock-dadd0d33666d).
  stormcos: BOOT.md "A static boot-NIC address", image specs' ip=dhcp comment. **Closed 10-08** (143642a; guards PASS on a VM).

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #362: API VIP on the masters

- Items 2 (caps: boot.d keeps the full set until stormpump#47; then stormlb needs caps add NET_ADMIN NET_RAW) and 3
  (stormlb tier-0 ro since #352) already true. Item 1: stormcert-init `--ip …,${CLUSTER_VIP}` + env_default
  CLUSTER_VIP="" after stormcert#71 (P2, filed: skip empty items), stormcluster#21 (writes env.d; asked who restarts
  the spec), stormd#43 (env_default stormd). #362 --after all three.
  **11-06:** caps + tier-0 true. SAN: stormd expands only NODE_* (stormd#72), stormcluster writes the wrong spec since #559 (stormcluster#90). #362 --after both. Then --ip ...,${CLUSTER_VIP} + env_default on stormcert-init + stage with and without.
  **11-06 later:** both closed. cluster_vip_san (asks the staged stormd by running it, else leaves the line), vip-san.sh; VM PASS aa799d8; stage requested; #362 --after stormcentral#360. Closes on https://<vip>:7443 verifying on a real pair.
  **Closed 11-07:** stormcentral#360's form step: /readyz 200 at https://192.168.16.96:7443, TLS verified against the node's CA (run c9aafb939f, 12.65); the same check passed in the closing runs (12.70 b8a2d7f96a, 12.71-flowsdn dc28256b39).

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — test/performance crawl since 10-05

- Filed: stormblock#339 (P1, pvetest1 11.93 initramfs root ready +23.7→+46.2 s, apiserver 99→170 s, c2f4507), #398 (P1, ours:
  11.89 member set +34 s to apiserver on Dell 11.89 and pvetest1 11.93, stormblock unchanged on the Dell — bisect from
  pvetest1's syslog), rustkube-node#190 (P2, pvetest1 11.91 warm VM guest-up 14.5→46.8 s), rustkube-node#191 (P2, server3
  11.91 reboot network workloads 30 ms→36 s), nana#146 (P2, CI red since 10-06: private children fetch).
  Comments: #372 (pvetest1 11.93 VM probe fails the same way), stormcentral#397 (Dell reboot firmware 60→82 s = the 11.88
  reboot regression), stormcentral#459 (server8 11.91 checks failed, silent), rustkube-node#95 (cold sandbox outliers).
  Already tracked: test-run errors (stormcentral#526 dev retired, #512 registry did not list, #466 interrupted, #476 uninstalled
  blades, #438 did not finish), fio.ext4.rs "no results" = rustkube-node#136, stormpump stop 30 s = rustkube-node#174, stormvm
  64Mi = rustkube-node#164, failed-start = stormvm#21, qa golden 401 = stormcentral#133, pvetest2 11.80 initramfs 414 s =
  stormblock#321, claim under flow-over = stormblock#338/#269. Dell 11.80→11.82 and pvetest1 11.88 spreads = noise (#245).
  **22:15Z recheck:** no new samples, test runs or CI since 21:52Z; pvetest1 11.94 install running (flow-over).

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #227: sectionsystems on every node

- Now: Event identity: 96-sectionsystems.yaml (SA, get nodes, create/patch events in default), stormcert-sa-sectionsystems
  mint, stage check; registry config [kube] token_file (component edit). Unit + image members (sectionsystems, -data,
  -logs; 3 mounts) wait on #259 (cilium cmdline 13 B spare). The unit is the issue's sketch (host profile, share uts
  pid, sbrun ro, /dev, /sys ro, release ro, tier-0 ro). Engine: its DELETE of its own ro export may be gated once
  #368 enforces (check then). **10-07:** stage PASS (285 s); set golden-rustkube-*-e6f9cea5e6ce @04cc3e1 (#306/#332/#333),
  golden-sectionsystems-307ff267fa59 (#226); #227 --after #259.
  **10-10:** #259 done, but port 9103 clashes with stormlb's VIP API (127.0.0.1:9103 on every SNO) → stormlb#30 raised to
  P1 + proposed; #227 --after it (then members + unit + start on every node).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #384 (P1): control-plane metrics behind a token

- rustkube#90: /metrics on 6443/10257/10259 needs a bearer (SAR get /metrics). Both steps: SA kube-system/ironprom
  bound to rustkube's system:monitoring (95-ironprom.yaml) + ironprom.token mint; serving pairs
  kube-{controller-manager,scheduler}-serving; --tls-cert-file/--tls-private-key-file on both; liveness https;
  ironprom-node.yml 3 jobs https + ironprom.token (not node-admin); check-metrics `kube` auth; ironprom-node.sh
  guarded. **Pairing:** cm/scheduler goldens with TLS need an apiserver golden that mints the pairs (else the
  port never opens and liveness restarts them) — stage all three together. **Done 10-07:** stage + ironprom-node PASS
  (322 s); golden-rustkube-{apiserver,controller-manager,scheduler}-bdae980c6ca5 @ef1396c (#306/#332/#333, ship
  together; apiserver supersedes 9da351459192); `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #270: stormcert one-shots beside stormcert-init

- stormcert 32b8255 (in e38dcdb, the shipped one) locks init/keypair, so: dropped depends_on stormcert-init from
  stormcert-sa + 15 client/serving one-shots; apiserver now after init and sa; sa-tokens/node-admin stay after sa;
  server and renew unchanged. Stage check: all no-dep one-shots at once on a blank tier-0, one ca.crt. BOOT-TIMING.
  **Done 10-07:** stage PASS (17 at once, one CA); golden-rustkube-apiserver-9da351459192 @ff6725c (#306, supersedes
  fb2a0303d598); `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #288: VirtualMachineInstanceMigration CRD

- Appended to 90-virtualmachineinstances-crd.yaml as proposed (rustkube#184 closed), stage check, CLUSTER.md CRD table
  (+ stormraid row from #293). **Done 10-07:** stage PASS (325 s); golden-rustkube-apiserver-fb2a0303d598 @848a5db
  (#306) carries #288, #289, #279, #293's manifests and #152 (9153); #288/#289/#279/#152 `shipped`.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #279: stormcluster :9102 pairs

- Two one-shots in the apiserver golden: stormcert-serving-stormcluster (node name/addr + localhost/127.0.0.1),
  stormcert-client-stormcluster (CN stormcluster:${NODE_NAME}, O stormcluster:nodes), at stormcluster's default paths;
  stage check (verify, purpose, SANs, subject); SECURITY.md 9102. **10-07:** stage PASS on a build VM (268 s); golden
  aborts on stormcentral#362 like #289; one apiserver golden for #279+#289+#293 after it.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #289: stormcert server signs with the node CA

- `--tier0 /data/stormcert` on the server (stormcert#49, 3653db3); stage check: config, --help, served cert chains to
  tier-0 ca.crt. SECURITY.md 9098 row. **10-07:** stage PASS on a build VM (275 s); `component stage` aborts twice
  at the stormd input = stormcentral#362 (P0); #289 --after it, then golden + `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #293: stormraid controller on every node

- Owner: all nodes, `stormraid daemon --kube`. Now: 94-stormraid-crds.yaml (stormraid v0.16.0 crds.yaml verbatim + addon
  label), 94-stormraid.yaml (SA, stormraid-controller role verbatim, binding), stormcert-sa-stormraid mint, stage
  check, storage-rbac.sh allows named controllers (own kinds, no delete). Daemon half: needs an image member
  (stormraid:/p/stormraid, ~23 B; cilium cmdline has 13 spare) → after #259. Then: unit with host /dev /sys,
  tier-0 ro, --kube --node ${NODE_NAME} --kube-apiserver https://127.0.0.1:6443 --kube-ca /etc/stormcert/ca.crt
  --kube-token-file /etc/stormcert/stormraid.token; nodes have no udev, so no /dev/disk/by-id (the controller
  resolves wwn via sysfs; --scan glob must not be by-id). Verify: stage apiserver on a build VM (stormcentral#544).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #36 (P3): PVC blanks on the node's drive

- Done in code elsewhere: the image keeps 5 small blanks as the no-drive fallback (owner's note on #36); the kubelet
  mints every larger class (4Gi–1Pi) on the node's engine, role data = local data slab (rustkube-node#45, #151
  capacity). stormcos: STORAGE.md paragraph. Verify = rustkube-node medium (mints 4Gi..1Ti) passing on a node; it has
  never passed (test-machine errors; builds off = stormcentral#544). #36 --after it.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #177 (P3): GPU drivers — deferred by the owner

- Owner 10-07: "We dont need them now." Nothing built; stays open at P3 with its four questions; queue item withdrawn.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #266: kernel requirements

- deploy/kernel-requirements.txt + check-kernel-config.sh, run on the fetched kernel after depmod; goldens.md. Verify:
  ONLY=modules stage on a build VM (7.2.8-200.fc44); tell flowsdn#3; close.
  **Closed 10-07:** "all 6 required options present" on 7.2.8-200.fc44 (build VM); flowsdn#3 told.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #243: LICENSE

- MIT text from minismbd (Copyright (c) 2026 Glenn West, as every owner MIT repo); fs-scale license field; README.
  Verify: GitHub license API + cargo metadata on a build VM; close.
  **Closed 10-07:** GitHub reports MIT from LICENSE.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — goldens for #352/#363/#330/#320 (+#373)

- Stage on VMs works again. #373: stormpump e30845ec8666 + stormblock 9e02422a8464 + initramfs blob-f3d37a87bb22d387 (master:
  11.92 with registry v0.39.1). #352/#363/#330/#320: apiserver + stormpump b2bcb83ab712 (19adee0, stage PASS on a build VM);
  stormimds/stormlb service goldens rebuilt for their registry configs. Found: ironprom#44 (exits on missing cert_file),
  stormcert#69 (wildcard re-issued every renew). #320 still needs stormconsole#55 for the console config.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #363: router certificate

- Mint stormcert-serving-router (*.storm1.g8.lo + node name/addr), stormlb tier-0 mount from #352; [router.tls] = stormlb#21.
  Per-site zone filed #379 (P3). Verify with SC_BUILD_VM=1 stage; golden waits on the bootstrap (#373).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #352: stormdrive TLS — paused for P0 #373 (nothing changed yet)

- Plan when resumed: (1) mint stormcert-serving-stormdrive next to vmimages'; (2) tier-0 mount already there (#296);
  (3a) ironprom-node.yml stormdrive job: scheme https, tls_config ca + a node-CA client pair (mint `ironprom` client);
  (3b) 85-routes drive.storm1: `storm.io/backend-protocol: https`; stormlb needs `backend_ca_file=/data/stormcert/ca.crt`
  (registry) and a tier-0 ro mount in its unit (has none); (3c) check-metrics: https://$NODE:9092 with a `storage`
  auth kind + STORAGE_TOKEN; (3d) the stormdrive test Job SA (per-run ${NAMESPACE}) needs storage-viewer: ask stormcentral
  how test SAs get roles. Builds blocked on stormcentral#107 (dev retired).
  **10-07 resumed:** (1)(3a)(3b)(3c) done; (3d) = stormdrive's own test/requires.toml cluster_read (told on stormdrive#19).

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #330: stormimds kubelet credential

- SA kube-system/stormimds (93-stormimds.yaml), mint stormimds.token, unit tier-0 ro, registry [kubelet] token_file.
  Kubelet authorises nothing → rustkube-node#180 (P2). Unverified: builds wait on stormcentral#107.
  **10-07:** stage check PASS on a build VM; goldens → stormcentral#521.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #327: Cilium listeners — blocked

- Copy must include stormcos-cilium#18 (L2) → blocked; builds → stormcentral#107. Design gaps posted: per-node certs vs
  cluster Secrets (wildcard SANs, cluster CA), a Secret-writing one-shot, Cilium host firewall scope. --after both.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #320: vmimages TLS

- Mint stormcert-serving-vmimages; console authenticates with its existing stormconsole-client pair (vmimages accepts
  node-CA client certs + SAR) → 89-vmimages-console.yaml (User stormconsole, storm.io cloudimages*), no shared token.
  Stage check written. Not verifiable: dev retired, sc-build/stage wait on stormcentral#107. Console side stormconsole#55.
  **10-07:** stage check PASS on a build VM (`SC_BUILD_VM=1 sc-build` works); golden → stormcentral#521; --after it + stormconsole#55.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #373 (P0): engine reads the registry's blobs

- 00-stormblock: volume sbreg /data/registry, mount at /srv/registry ro; 10-registry: SBREGISTRY_ENGINE_BLOB_DIR=
  /srv/registry/sbregistry/registry/blobs (registry v0.39.1). Found: stormblock image lacked /etc/stormcert (#296's mount
  silently skipped, stormpump#102) — mkdir etc/stormcert + srv/registry. Doing: stage stormpump+stormblock, goldens.
  **10-07:** harness PASS at a9d4e67; dev retired by the owner ("No more dev"), stage can't run → --after stormcentral#107.
  stormcentral#107 closed but stage still targets dev (bootstrap of the build-VM stormcentral pending) → filed
  stormcentral#521 (P0); #373 --after it; master asked.
  stormcentral#521 closed 13:13Z but stage still targets dev (fix not running yet); asked on #521 + stormcentral-21 to
  keep it open until a stage runs on a VM.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #321: public pulls only at the forge

- Nodes unchanged (off is the owner's wish); builds import pins by digest. Forge env = stormcentral#516 (P3). FORGE.md.
  Verify pins are digests; close.
  **Closed 10-07** (9fceb11; 4/4 pins are digests).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #200 (P1): console auth — waiting on the owner

- stormconsole#102 done (v0.31.0 auth_token_file); token minted; mount there. One registry line left. Asked: closing
  :9094 blinds sessions' node-log reads (logs plugin, the #372 diagnosis path): (A) close now + stormcentral credential
  after (rec.) / (B) logs read open meanwhile / (C) hold.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #372 (P0): 11.89 VM probe

- Cause from the Dell's syslog: sbregistry media import of fedora:44 reads a missing blob (No such file … blobs/sha256/
  28680fe5…); vmimages has no image, VM Waiting. Registry 11.88 cc6828b → 11.89 8218992. Filed stormblock-registry#95 (P0,
  approved); #372 --after it; master told (rollback option: registry 564c9e7e9a5f). #337 closed (Dell healthy on 11.89).

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #65: platform deck

- Passes ran 09-30/10-02 (issues filed). Left: docs/presentation.md — written, in the user-words guard; README ports
  rows fixed; filed #371 (stormd TLS on). Verify: user-words + marp render on dev, close.
  **Closed 10-07** (db17a79; 11 slides rendered on dev).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #316: storage taint tolerations

- DaemonSets (cilium agent, flowsdn agent, masquerade) tolerate all already. CoreDNS fixed; cilium-operator +
  hubble-relay = stormcos-cilium#21 (generated). storage-tolerations.sh. Doing: stage apiserver, golden, `shipped`.
  **Done 10-07:** PASS; golden-rustkube-apiserver-d2f95d20fd13; `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #290: stormstorage tier-0 + PV/PVC read

- Mount done in #296 (67d36ce). Gap: its SA token only had storage-admin → PV/PVC reads would 403; added
  stormcos:stormstorage (get/list/watch PV, PVC) + stage check. Doing: stage apiserver, golden, `shipped`.
  **Done 10-07:** golden-rustkube-apiserver/stormpump-91ed045a30fb (fe768f1; stormcentral#515 filed: stage ignores
  deploy/manifests changes); `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #296 (P2): destructive callers get storage-admin identities

- Callers moved (stormcluster#27, stormstorage#47, stormdrive#46). The engine's admin token never leaves its container
  (no /run/stormblock-admin host mount) and would race the services at boot, so: SA route. 88-storage-identities.yaml
  (stormblock-reviewer role; SAs stormblock/stormdrive/stormstorage; storage-admin → stormdrive, stormstorage,
  stormcluster); mints in the apiserver golden; engine unit tier-0 ro + STORMBLOCK_KUBE_*; stormdrive/stormstorage
  units tier-0 ro; registry [kubernetes]/[forge] token files (stormdrive controller=false: Drive CRDs not shipped,
  filing). Audit stays until a release carries it; then a follow-up drops it.
  **Done 10-07:** stage + storage-rbac PASS at 67d36ce; goldens stormpump/apiserver 5fd78d266e5e, stormdrive 6fceafa2c0d9,
  stormstorage 5cb47c094771, stormcluster 7d3d11b1ec41; `shipped`. Enforcement #368 (after #296), Drive CRDs #369.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #166: stormdrive /sys writable

- hostsys /sys rw in the stormdrive unit (as stormblock's), comment lists the four writes; stage check. Doing:
  ONLY=stormpump stage, golden, `shipped`, note on stormdrive (its README says the golden cannot).
  **Done 10-07:** stage PASS; golden-stormpump-c809d4b09635 (#309); `shipped`; noted on stormdrive#7.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #198: flowsdn comments

- build-goldens comments corrected (flowsdn.io, no Hubble, socket REST subset; CNI copied by the DaemonSet's
  install-cni init). **Closed 10-07** (502131a, syntax + guard PASS on dev).

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #119 (P2): stormcert renew in the apiserver golden

- [[process]] stormcert-renew last, depends_on init+sa only (an ignored failed one-shot never satisfies, stormd README),
  restart. Harness: mint loop limited to one-shots; renew --once exit 0, pairs kept. Doing: stage apiserver, golden.
  **Done 10-07:** stage PASS (11 pairs kept); golden-rustkube-apiserver-a0b0dd6c31a7 (#306); `shipped`.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #102: console liveness /healthz

- build-goldens.sh and registry (component edit) → /healthz. Doing: console golden, check its stormd liveness URL; close
  #102, comment stormcentral#226.
  **Closed 10-07:** golden-stormconsole-0b5fb230dea3 config digest = template with /healthz.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #127 (P2): production node gates refreshed

- Done: power cuts (stormblock#171), auth claims (#104), local boot (stormbootx#3/#11, stormuefi#4, stormblock#123).
  Open: stormblock#172 (P0), stormcentral#225, #50 + stormcos_qa#16 soak, #140 file service, #64, #132 (shipped);
  multi-drive not shown on hardware. --after the open gates. Tracker, not closable until all are shown.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #125 (P2): orphaned ublk before sync

- Stage builds use `sync -f` (immune); the unstaged path's global sync is guarded by deploy/ublk-orphans.sh (no holder
  of /dev/ublkc<N> = orphan; root only, else skipped). Test with fake /sys + /proc. Verify on dev, close.
  **Closed 10-07** (1129cdd; test PASS on dev; root path not exercised).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #128 (P2): optional servers contract

- Decisions closed (stormcos-options#2–#5, #138); stormoptions v0.1.0. docs/OPTIONS.md written; filed stormpump#101 +
  stormcos-options#9 (install-config options). Left: #346 (after #259), stormcentral#81, options#8/#1, #140. Close
  #128 as the contract (done + documented), work tracked there.
  **Closed 10-07** (dc61e70).

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #219 (P2): StormBootUpdate path — waiting on the owner

- stormbootx judges the trial (pass on attach) and since stormbootx#90 the claim carries update/update_serial; the
  engine keeps no record (stormblock#177). Asked: (A) claim path via stormblock#177 (rec., #219 superseded) /
  (B) node one-shot reads the EFI variable and reports per MAC.
  **Closed 10-09** as superseded (owner: A): stormblock#177 records claims with update/update_serial; canary = stormcentral#286.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #181 (P2): --locked everywhere

- 7 builds lacked --locked (stormpump, registry, rustkube, stormcert, stormcoredns, rustkube-node, service_golden); all
  repos commit Cargo.lock. Added + deploy/test/locked-builds.sh; harness fetches stormcoredns. Verify: locked-builds +
  ONLY="stormpump registry rustkube-apiserver rustkube-node coredns" stage; close.
  **Closed 10-07:** 1256fe6, guard + 5-golden stage PASS.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #169 (P2): ship profile dist

- cargo_profile/profile_flag in build-goldens (stormcentral's rule), musl_bin + stormpump/irondirectory/flowsdn paths
  follow it; every `cargo build --release` replaced. Stage check: stormblock golden == target/…/dist/stormblock.
  Doing: `ONLY=stormblock` harness, then `component stage stormblock` (golden + initramfs), `shipped`.
  **Done 10-07:** harness PASS (golden == dist, 23.7 MB); golden-stormblock-66368e4b66a7 (#353), initramfs
  blob-ad0e0c2ea72be905 from it; `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #176 (P2): SA key is cluster material

- Nothing distributes sa-token (adopt carries node cert/anchors only; PromoteRequest only etcd). Filed stormcluster#38
  (P2: promote carries the keypair, write before role=master, refuse otherwise) and rustkube#223 (P3: repeatable
  --service-account-key-file for rotation). CLUSTER.md note. #176 --after both; stormcos then adds the second
  verifying key path for rotation if needed.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #25: PKI restart hook + enrolment

- Enrolment built (stormcluster enroll → stormcert Enrollment: endpoint/caPin/expiresAt/boundHost/singleUse; stormcert
  policy + CAS). CLUSTER.md fixed. Restart hook: filed stormd#44 (restart?wait=healthy) + stormcert#68 (driver: k8s
  rollout via restartedAt, or stormd), P2, #68 after #44. Renew loop = #119; kubelet re-read = rustkube-node#77. Close.
  **Closed 10-07** (7f6cbef, user-words PASS).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #214: stale cross-references

- Fixed every item: kernel/README (history), BOOT (stormupdate, NIC wake, SMBIOS from EFI, StormBootTag, #58), goldens
  (open boot paths), RUNTIME (ABI numbering, machine domains built, adopt-ublk), CLUSTER (ntp switch, multicast from
  stormpump, beacon built), STORAGE (stormcentral composes), FORGE (pallets passthrough, pre-v17), README/CLAUDE #188,
  stormcluster [node] table dropped, #105/§1 plan notes. Verify: user-words + ONLY=stormpump stage (bash -n) — then close.
  **Closed 10-07:** 90e8eac; user-words + pallet-label PASS.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #271 (P2): forge peer for sbregistry — waiting on the owner

- sbregistry replication built (#27/#53, sites pull, fallback). The forge URL + robot credential are per site and the
  forge moves (#187), so not baked. Asked: (A) install-config forge.url + pullSecret, else the boot server (rec.) /
  (B) forge.<baseDomain> / (C) bake forge.g16.lo. Then stormpump writes /state/config/registry/replication.json
  (beside stormpump#98), registry unit env, install check.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #272 (P2): formfactor row

- stormcluster#18 reads `formfactor` (+ optional `network`). Doing: FORMFACTOR=server|laptop in build-goldens, rows
  network/formfactor beside edition, goldens.md table, stage check (ONLY=stormpump); stormpump golden; `shipped`.
  **Done 10-07:** stage PASS at 1a87b01; golden-stormpump-9201846f690e (#309); `shipped`.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #248 (P2): VLAN mode — after #249

- Its owner points (shared by pods/VMs, per-pod override) = #249 Q2/Q3 (needs-owner). --after #249; file
  network-operator/stormpump/rustkube-node/stormvm issues once answered.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #276 (P2): optional module images — waiting on the owner

- 11.82+ carry core modules only (eeb6fc0434f2). flow_over_ms recorded once since (pvetest2 11.82 1526 s), never
  before: compare after stormcentral#363 goes live. No laptop edition exists. Asked: GPU image (A) asked-for + offered
  on detection (rec.) / (B) automatic / (C) automatic with opt-out. Then stormblock (pull from tier 2), stormpump
  (runtime mount), stormcos-manifest setting.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #260: FORGE.md day 2

- FORGE.md next-forge section rewritten (every SNO a forge, stormcluster#16 switches it, #283 token); #187 re-queued
  --after stormcentral#416, stormblock-registry#70, stormcentral#225 (not storminstall#7/#82); #90 told [nvmeof] is engine state.
  **Closed 10-07:** e368ff5, user-words PASS.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #251 (P2): two storage tiers, design

- docs/STORAGE-TIERS.md: tier on the slab (stormdrive) → stormstorage pool across nodes → StorageClass (stormblock-csi via
  stormstorage, owner 10-06); storage nodes = role storage day 2 (stormcluster#25). Filed stormdrive#50 (P2, DrivePolicy:
  per-node tier + 520 reformat + enrol); stormblock-csi#21 → P2 (`pool` param). Left: stormstorage#32, stormcluster#21,
  #241 (owner), #357/stormblock-csi#40, stormcentral#349/#337, stormblock2 BMC+tag (owner). Then stormcos ships classes +
  pools config.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #294 (P2): console client pair for stormcluster :9102

- stormconsole#89 done (v0.29.0, [stormcluster] ca/cert/key, https default with a CA). Doing: mint stormconsole-client
  (CN stormconsole, no org: reads only) in the apiserver golden + stage check; registry `component edit stormconsole`
  config [stormcluster] https + node CA + pair; stage apiserver; console golden; live = console card on an install.
  **Done 10-07:** stage PASS at ac1940d (also fixed the #148 check's race); golden-rustkube-apiserver-ef8bee58969a (#306),
  golden-stormconsole-ed8d7a15fa65 at v0.29.0 (#324; head broken = stormconsole#106); `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #241 (P2): shared engine token — waiting on the owner

- Engine: per-node api_token; Kubernetes bearer (TokenReview+SAR) only for destructive verbs (stormblock#274);
  stormblock clustering assumes a shared management.api_token, stormcluster mints none. Asked: (A) bearer for ordinary
  verbs too + ClusterRole, no shared secret (rec.) / (B) shared token via stormcluster + tier-0 / (C) both.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #269 (P2): bastion = day-2 role? waiting on the owner

- Facts: stormblock#206/#272/#287 done (forge on every SNO), stormcluster#16 (off on members, pair allowed),
  stormpump#88 (roles= start lines, live). No `bastion` role exists; stormipmi starts only under PROFILE=bastion; no
  negated roles=. BASTION.md forge section rewritten, #206 gap dropped. Asked: (A) every SNO starts stormipmi, drop
  PROFILE=bastion (rec.) / (B) `bastion` role (manifest Role, stormpump role + negation, stormcluster op + taint) /
  (C) keep the profile as a stage test only.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #249 (P2): multi-NIC — waiting on the owner

- Design umbrella (rustkube-node CNI per attachment, stormvm NIC per attachment, network-operator objects), shape
  tied to #248. Asked on #249 (needs-owner): (1) Multus NetworkAttachmentDefinition + KubeVirt multus networks
  (rec.) vs own CRs; (2) #248 VLAN CR renders NADs, shared by pods and VMs (rec.); (3) namespace default VLAN
  overridable per pod/VM (rec.). Then one issue per component + the NAD CRD in stormcos.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #148: stormcert --tls-name

- 9a11a36 (+ stage check that the served cert names the address, 8fd0e8f/4b495e9); SECURITY.md 9098 row. Stage PASS;
  golden-rustkube-apiserver-815dc87e522c (#306); `shipped`. #359/#360 (my intermediate runs) closed.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #151: storageCapacity

- 11.88 (both flavors) carries rustkube-node a318daf (has #62); pvetest1 publishes stormblock-storm-003101. Flipped
  46-csidriver storageCapacity: true + Reconcile, stage check. Doing: apiserver golden, `shipped`; live = oversized claim
  Pending with a capacity reason, a normal one binds (next install).
  **Done 10-07:** stage PASS; golden-rustkube-apiserver-15cd75805f53 (#306, pairing noted); `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #346: stormoptions

- Its 3 mounts cost 97 B (cilium 2131, flowsdn 2068 > 2047). Queued --after #259 (phase 2 → stormcentral#496), like #208.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #220 (P1): consoles

- Both, as discussed on #220: option 1 now (console=ttyS1,115200 before ttyS0 in both specs, 2034 B cilium), option 2 =
  stormuefi v0.9.0 SPCR (stormuefi#23 closed), shipping with the ESP golden (stormcentral#215). Live: a blade install's
  SOL shows kernel lines (stormnic-mlx4#12 HW-check 15).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #215 (P1): LoadBalancer pool

- Owner: A (install-config networking.loadBalancerPool). stormcos: 56 Cilium LB CRDs (v1.20.2, applier skips kinds not yet
  served), 57 link -> /state/config/lb-pool.yaml (cilium-gated), 58 L2 policy on stormbr0, enable-l2-announcements.
  Doing: stage check, apiserver golden; file storminstall (field), stormpump (write lb-pool.yaml), stormcentral (test
  machines get a pool); #215 --after them; live = a LoadBalancer Service gets an address and answers ARP.
  **10-07:** stage PASS; golden-rustkube-apiserver-2937b32bfb36 (#306); filed storminstall#15, stormpump#100, stormcentral#498
  (P1, proposed); #215 --after all three.
  **10-17:** all three closed; address verified live by stormcentral#498 (server1 12.21, 17.4 s); pool on pvetest1 seen. ARP off the node
  not seen (pvetest1 reinstalled under me, Dell off; test Service removed) → stormcentral#922 (P2, install check fetches it); #215 --after it.
  **10-20:** stormcentral#922 closed (golden-stormcentral-26a7ecabf16a installed: lb_pool makes a backend, fetches its marker via the
  address off the node). No cilium install since (pvetest1 12.37 = 10-19 11:24Z). Status on #215; wait-owner --until the next cilium
  install logs 'answered off the node' (read it: console/<machine>-*.log or the install result); a failure → file on its cause.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #170 (P1): snapshot CRDs

- 91-volumesnapshot-crds.yaml (external-snapshotter v8.6.0, verbatim; rustkube e2e proves it) + 92-kubevirt-snapshot-crds
  (VMSnapshot/VMRestore v1beta1, open, /status). snapshot-controller split to #357 (needs stormcentral#272: image goldens;
  stormblock-csi#40 sidecar). Doing: stage check, apiserver golden, `shipped`; live = stormvm medium (VM snapshot) on a release.
  **Done 10-07:** stage PASS (5 CRDs); golden-rustkube-apiserver-66c56e87ca78 (#306); `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-07 — #91 (P1): ext4 at PB scale

- 2 (raw block) done in rustkube-node#67 (Block mode to 1P, classes ext4); 4 (XFS) not forced; 3 (bigalloc) =
  mkfs.ext4.rs#12 (P3, unimplemented). Doing: tools/fs-scale on mkfs.ext4.rs v4.1.0 (after #9/#10), SIZES 16T 64T
  256T 1P; STORAGE.md table; close with what is left named (1 PiB fsck = mkfs.ext4.rs#11; engine on v4 =
  stormblock#300/#289; node mount = #328).
  **Closed 10-07:** v4.1.0 clean to 256 TiB at the default ratio, 1 PiB formats (fsck = mkfs.ext4.rs#11). 9ffb6e6.

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #208: stormupdate on every node

- Waits on #259 phase 2 (→ stormcentral#496): its 3 mounts don't fit the cmdline (2013 + ~76 > 2047), and the file is
  ignored while the line has a list. Then rebase wip/208-stormupdate: mounts in the file; unit also mounts
  /run/stormblock-admin ro (engine admin token for stage/activate/rollback). Queued --after #259.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #259 (P1): mount list off the cmdline

- stormblock#262 (file) and #288 (optional ?vol, ef4c376, stormblock main 10-06) done; no initramfs blob has ef4c376 yet
  (11.88: 9cbe6ca). Phase 1 (now): stormpump golden writes /etc/stormblock/mounts from image.toml's cmdline list
  (edition volumes ?-optional, release: added); stage check = compose's per-edition line. Unused while the cmdline has
  its list. Phase 2: drop the list from image.toml once compose refuses pairing with an initramfs < ef4c376 (stormcentral
  issue) and an initramfs >= ef4c376 exists (`component initramfs`). #208's wip branch then rebases on this.
  **10-06:** phase 1 stage PASS (cilium 65, flowsdn 63 = compose); golden-stormpump-85893b2c6324 (#309); initramfs
  blob-80a02048013b8a4b @141d419. Filed stormcentral#496 (P1, guard); #259 --after it for phase 2.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #239 (P1): first boot regression

- pvetest1 fixed by 11.82 (flow-over fixes). server3 last installed 11.79 (426 s); its SOL has no kernel lines (#220).
  Asked master-a2 for a server3 install of 11.88+ (also told it about #337). Close if back near 290 s, else stormblock.
  **Closed 10-07:** server3 11.88 apiserver 246.9 s (11.65: 290.3, 11.79: 426.8). Also #205 closed (all pods on every 11.88).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #200 (P1): console auth

- The console has only an inline `[api] auth_token`, and its config is in the shared service golden (one secret on every
  node, published on forge). Filed stormconsole#102 (P1, `[api] auth_token_file`, closed while missing); #200 --after it.
  Done now: per-node mint console-admin.token in the apiserver golden + stage check. Left after #102: `component edit
  stormconsole` config `[api] auth_token_file = "/data/stormcert/console-admin.token"`, SECURITY.md 9094 row, verify 401.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #183 (P1): testbed route

- The managed route exists in stormcentral (testhost list/install/lease, test run; pve VMs made by install #208, destroyed
  after use #392); pair = pvetest1 + pvetest2, flavor under test (stormcentral#383, master). Doing: docs/TESTBED.md,
  make-testbed.sh removed (root ssh). Verify: the master's 11.88-flowsdn install on pvetest2 (21:30Z) delivers a
  usable flowsdn node through that route. Cluster across the pair = stormcentral#360.
  **Closed 10-06:** pvetest2 11.88-flowsdn via stormcentral (VM remade, checks PASS, 301/300 after power cut); pvetest1 passed
  earlier. Doc guard PASS at 2bae205.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #216: fips-base stage

- Everything else on #216 already passed (master's note). Left: platform stage of fips-base → "named in ONLY and not
  staged". Cause: fips-base/irondirectory sit inside the control-plane block whose wanted_any guard didn't name them;
  ONLY=fips-base alone skipped it (the harness passed only with fastetcd in ONLY). fc08f16 + deploy/test/only-guards.sh.
  Doing: harness ONLY=fips-base alone, then `component stage fips-base`, close #216.
  **Closed 10-06:** moved both sections out of the stormd block (f524572); harness PASS; golden-fips-base-4eec6688a200 (#342).

### 000000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #281 closed; Dell down (#337)

- #281 was check-metrics' exit 1 (a report) filed by sc-build: run it with SC_BUILD_NO_ISSUE=1 (8923eb3). Re-run ~20:50Z
  found C2NR0Q2's engine :9090 and apiserver :6443 refused since ~20:55Z (apiserver pid null after a liveness kill,
  logs hang) → #337 (P1, master's: SOL, power-cycle/reinstall). Recheck stormcluster's stormd :9202 on a working node.
  22:20Z: master power-cycled (off hung), reinstall 11.88 queued (lease 6c50ed360c); server3 11.88 install queued for #239.
  10-07 02:00Z: the 11.88 reinstall failed at preflight (forge serves no intents; 11.88 = the Dell's last install); in the
  power-off window until 06:00 CDT. Told master: install a different release. #337 --after stormcentral#198.

### 00000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #132 (P1): fastetcd backups

- fastetcd-backup 2G blank (data1, data slab 13.3/16 GiB), cmdline fastetcd-backup:/d/fe-backup (cilium 2013 B, flowsdn
  1950 B: both now under stormuefi 0.8's +106, the fix is #208), 30-kube: volume febackup /data/fe-backup, mount at
  /data/backup after fedata, env FASTETCD_BACKUP_DIR. Doing: stage stormpump + fastetcd-backup, goldens. Live check
  (RECOVERED FROM BACKUP on a power cut) = master's install + power cut.
  **Done 10-06:** stage PASS at 8722b97; golden-stormpump-3ebbbf5a8159 (#309), golden-fastetcd-backup-3ebbbf5a8159 (#335),
  ship together; `shipped`.

### 0000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #282 (P1): roles= and env.d

- Done before (7dd3152ef6a5): roles= start lines every profile, stormcluster /state + tier-0 rw + agent. stormd#37 done
  (env_default), but the platform's stormd input golden is 8edb89c (09-29) and silently ignores env_default → fastetcd
  would start an empty cluster. Doing: env_default_flag in build-goldens (only if the staged stormd knows it, else the
  flag stays), fastetcd --data-dir / kubelet --apiserver, stage check. Filed stormd#43 (P1) for the input golden.
  Storage role: stormcluster#15/#25 closed, node side = stormcluster#21 (theirs).
  **10-06:** 87d1290 + a143d94; harness PASS (head stormd → env_default; #334 was my pipefail bug, closed). #282 --after
  stormd#43, then `component stage fastetcd rustkube-node` and close.
  **Done 10-07:** stormd#43 closed (golden-stormd-3e9d395470bf, 36a95f0); stage PASS (411 s, both env_default);
  golden-fastetcd/rustkube-node-c2f201fd4cb5 @adf4fcb (#335/#366); `shipped`.

### 000000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #250 (P1): storage security

- Children stormdrive#45, stormraid#8, stormblock#274, stormconsole#82 closed. stormblock 82a90ac's gate enforces by
  default and is in the newest goldens (2639a5d, 67bd313); 11.88's (9cbe6ca) predates it. Callers not moved
  (stormcluster#27, stormstorage#47, stormdrive#46, P3). Doing: STORMBLOCK_ADMIN_GATE=audit in 00-stormblock + stage
  check + SECURITY.md; stage stormpump. #296 → P1, callers → P2; #250 --after #296 (enforcement on), baremetalservices#25.
  **Done 10-06:** e95d69d, stage PASS, golden-stormpump-d1d51c49a35d (#309, pair with stormblock >= 82a90ac). #296 (P2)
  --after stormcluster#27, stormstorage#47, stormdrive#46 (P2); #250 --after #296, baremetalservices#25.

### 00000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #256 (P1): registry pull secret

- sshd + apiserver halves done (875131b, 7333dd7). Registry: sbregistry reads SBREGISTRY_UPSTREAM_AUTH_FILE (v0.25.0),
  but stormpump writes /state/config/pull-secret.json beside token-auth.csv, and boot.d `mount` is whole-directory,
  never optional. Filed stormpump#98 (P1: /state/config/registry/, made every boot); #256 --after it. Then: 10-registry
  gets `volume regauth /state/config/registry`, `mount regauth /etc/sbregistry/upstream ro`, the env, a stage check.

### 0000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #165 (P0): Dell VM probe

- Left on the issue: the 11.80+ vmimages has vco#22's clone (661ff75 in 8df56c7 = golden-vmimages-4e1ce4fc4655 in
  11.88), one more Dell install passes, the Dell's data-role room. 11.88 install (15:04Z): placement logged
  "sealed clone of media-28680fe5b371, already on the node" 15:08:27 (no second download). Probes wait up to 30 min
  on the flow-over (12155 extents left at 15:36) before claim + VM. Doing: wait for that install's VM result;
  close on vm_start_ms passing, else take vmimages/stormvm/rustkube-node logs. sda: 33 media errors (warning).
  **Closed 10-06:** 11.88 Dell install passed: vm_start 1.1 s, second VM 1.2 s, warm 1.0 s; data slab 1.87 TB free.

### 000000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-06 — #300 (P1): boot time, 10 s at a time

- Read the Dell's SOL capture C2NR0Q2-20261005-210407 (install + reboot, `.times` arrival) and both nodes' 11.88 logs
  (console :9094 logs plugin; it holds every node's syslog, split by `host`: Dell storm-06f96d, pvetest1 storm-003101).
  Scripts in tmp/boot300 (annot.py, lag.py, tl.py). Write-up: docs/BOOT-TIME.md.
- Found (same on metal and VM = P1): initramfs mounts 63 volumes one at a time (8.6–10.5 s, kernel clock);
  stormcert-init 5.4 s Dell / 5.7 s pve, finishing as the engine handover ("Adopted 65") ends; fastetcd starts before
  its cert and backs off (2–4 s). Reboot only: liveness kills fastetcd 15 s in (failure_threshold defaults to 1), then
  the apiserver (~20 s); flow-over finishing on the HDD under the boot. Dell only: firmware (CSIOR 23 s, floppy),
  ConnectX-4 cap9 2 s × 2 in stormbootx, ACPI IPMI 2 s in coldplug.
- Doing: stormcos fix = `failure_threshold = 3` on every liveness in build-goldens.sh + stage check; stage
  fastetcd + control plane goldens. File: stormcentral (serial capture on pve installs, step 1), stormblock (parallel
  mounts; handover window; flow-over under boot), stormd (start after a file exists), stormpump (coldplug off the
  start path), stormbootx (cap9), stormuefi (pallet list + 128 KiB reads). BIOS list for the owner on #300.
  **10-06:** liveness fix bf1fbe6; BOOT-TIMING.md "The whole node"; analysis on #300. Filed + prioritised: stormcentral#456
  (P1), stormblock#302/#303 (P1), stormd#38 (P1) — all four proposed; rustkube-node#160, stormpump#96, stormbootx#99/#100,
  stormuefi#25 (P2); data on stormblock#278. Left: stage check (tmp/stage300.log) → `component stage fastetcd
  rustkube-apiserver rustkube-controller-manager rustkube-scheduler` → `shipped`; the measuring is the master's install.
  **Done 10-06:** stage PASS (2nd run; 1st hit fastetcd#107, auto-filed #301 closed); golden-fastetcd-007cc449c75c (#160),
  rustkube-* 4d8b7c0232e8 (from 05811b1); `shipped`.

### 000000000000000000000000000000000000000000000000000000000. 2026-10-04 — test/performance crawl since 10-04

- One new sample: pvetest2 11.79-flowsdn (first flowsdn install) failed its probes (no pod network) = #261. Dell/server3
  11.79 and pvetest1 11.78 are already tracked (stormblock#278/#269). Test runs: stormraid short+medium passed at cf3ac24
  on pvetest1; three flowsdn runs hit 507 on push (pvetest1+pvetest2) = stormcentral#376. CI: nana red→green the same
  night (fixed); filed ironrdp-storm#5 (P3 label, not a stormcentral project: weekly Fuzz red since 09-27, no Azure secret).

### 00000000000000000000000000000000000000000000000000000000. 2026-10-03 — test/performance crawl since 10-03

- New samples: C2NR0Q2 11.72/11.76–11.79, pvetest1 11.71–11.73 + 11.78, server3 11.72 + 11.79. Filed: stormblock#278
  (P1, pvetest1 first boot +50% at 11.78 while flow-over runs; Dell 11.79 still 325 s after bc825e7), rustkube-node#144
  (P3, server3 11.72 reboot pods +137 s, warm VM guest-up +222%). Already tracked: claim/VM fails Dell 11.78 + server3
  11.79 = stormblock#269, Dell 11.76 claims = rustkube-node#140, blade sandbox = stormblock#264/rkn#139, pvetest1 507 on
  test push = stormcentral#376. Dell before 11.78 ran diskless (stormblock#268): not a baseline. CI: nana only (passing).

### 0000000000000000000000000000000000000000000000. 2026-10-03 — test/performance crawl since 10-02

- New samples: server3 11.62–11.65 + 11.69, pvetest1 11.65 + 11.69, C2NR0Q2 11.69. Filed: #239 (P1, 11.69 first boot
  +120–130 s before the apiserver on server3 and pvetest1; reboots flat), stormblock#263 (P3, server3 VM probe +16% on
  11.65), rustkube-node#133 (P2, stormcos_qa short pod terminal in seconds, no container state), stormblock-registry#62
  (P2, turbomode test golden never sealed). Comments: #165 (Dell VM probe still fails on 11.69, passes elsewhere),
  stormcentral#245 (server3 one-sample noise). Already tracked: 11.63 durability = stormblock#258, 11.64 reboot =
  rustkube#185, 11.65 Dell old slab = stormblock#261, server3 11.65 reboot = #231, server4 interrupted = stormcentral#251.
  CI: one run since 10-02 (nana, success).

### 00000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #92 (P2): PB scale on emulated drives

- stormblock#208 done (`emulated://<n>?size=256T|1P&backing=<dir>`, `/drives/{id}/emulate` fail, golden e0fa3ba8c191).
  Doing: tools/pb-scale (run.sh builds stormblock at a pinned rev, starts a real engine as stormbuild, no root, with
  160 × 256 TiB emulated drives on sparse backing; run.py drives the API): enrol + format slabs (time, RSS/PiB),
  1 PiB set, thin volumes, mkfs via fstemplates at 256T/1P, clone + snapshot, files + fsck, mirror fail + resync,
  restart (open time), API/UI list at 160 drives. Results → docs/SCALE.md. `sc-build 'tools/pb-scale/run.sh'`.
  **10-06:** #297 (mirror id) and #298 (read-back) fixed in e6ee4b6/1b6e03b; #299 = fs engine refused (died). Full run at
  head (tmp/pb92.log), then SCALE.md results + close #297–#299 on a pass.
  **Closed 10-06:** run.sh in order with budgets (#319), fs to 64T; PASS in 2712 s at d81427d. Results in SCALE.md. Filed
  stormblock#307 (restart 22–29 min, P2), #308 (mirror flush EIO 2/4 shelf runs, P1, `[known]`); 256T/1P = stormblock#300.

### 0000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #191 (P1): node name from DHCP

- stormblock#238 closed (1566f6c: option 12 → confirmed PTR → storm-<mac>, says why, sends option 12, FQDN). g16 pool
  sends DNS 192.168.31.252 (the API's `dns: null` is a different field), so PTR → stormblock1 should work even without
  microdns#14. Doing: `component stage stormblock` at head (golden + initramfs), BOOT.md. Live check (Node stormblock1
  on the Dell) = master's release + install.
  **Done 10-05:** golden-stormblock-e0fa3ba8c191 (#168) + initramfs blob-8aaab5eba650c099 at stormblock@08b6d72; `shipped`.

### 000000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #122 (P0): registry-data 4 GiB

- Owner chose A. d3aa3ef: registry-data blank 4G; stage PASS; golden-registry-data-67636bc8d7d8 (#292). `shipped`.
  Upgraded nodes keep their 64 MiB clone (option B would grow it).
  **Reopened 10-05:** compose 11.83 refused — slab reserves full sizes; [data_slab] 16G (storage 8G), slab-fits.sh;
  c426ac4; golden-stormpump-31038dc3bbad sealed; master told on #122.

### 00000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #229: stormpanel on tty8

- edc22c1: member stormpanel (/p/stormpanel), 50-stormpanel host task on tty8; stage PASS (21 start lines), cmdline
  1984. golden-stormpump-bb874ad86ba0. `shipped` (Alt-F8 check = master). Also 10-05: #151 --after #164 (publishing
  kubelet not in a release yet); #282 --after stormd#37; #122 waits on the owner (A/B/C).

### 0000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #143 (P1): cadvisor route

- f1e11c9: cadvisor HTTPRoute dropped (no DNS record; wildcard only). TLS+bearer in the golden waits on
  stormcentral#431 (P1, https liveness for service goldens). #143 --after it.

### 000000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #146 (P1): fastetcd mTLS

- bf15180: fastetcd https + client-cert-auth (tier-0 ro at /etc/stormcert), mints (serving fastetcd; clients apiserver,
  stormconsole, stormcluster), apiserver https etcd flags, console mount + registry [fastetcd]. Stage PASS (plain 000,
  no-cert 000, cert 200). Goldens ship together: fastetcd/stormpump 614ff77a3782, apiserver 9b13e578581b, console
  0ff677c771d5. stormcluster#26, stormcos_qa#51 filed. `shipped`.

### 00000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #38 (P0): lifecycle node side

- #268 closed (manifest [cluster]/[network] type). #282: roles= start lines every profile, stormcluster /state +
  tier-0 rw + kapi (stormcert-agent); stage PASS; golden-stormpump-7dd3152ef6a5. stormd#37 (P1, env_default) for
  fastetcd data dir / kubelet apiserver URL. #38 --after stormd#37, stormcluster#21. Storage role: owner (stormcluster#25).

### 0000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #208 (P1): stormupdate on every node

- add-component.py edits on branch wip/208-stormupdate: cilium cmdline would be 2050 > 2047. stormblock#262 (mount
  list in /etc/stormblock/mounts) is done but one stormpump serves both flavors → asked stormblock#288 (P1, optional
  `?vol:path` entries). Then: write the list into stormpump, drop rd.stormblock.mount=, guard against older
  initramfs, rebase the branch; unit mounts (data, release ro, sbrun ro, stormcert ro, /dev), SA token + stormupdate
  rbac/crd manifests, registry [kube]. Shared /p for test goldens = stormpump boot.d propagation (filed).

### 000000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #280 (P0): drivers by PCI ID

- Exists: initramfs modalias passes + mlx4 halves (stormblock#250), stormpump coldplug() + modules-load.d mlx4_en (#211).
  Done c66000d: modprobe.d softdep mlx4_core post: mlx4_en; golden-stormpump-48a7389895b1 (also ABSENT fix).
  stormpump#91 (new, P0), #65/#75 raised to P0. server8 consoles all end in UEFI (SOL keepalive lost at
  stormnic-mlx4): no Linux evidence; asked the master. #280 --after stormpump#91, #75.
  **10-05 later:** stormpump#91/#65/#75 closed; golden-stormpump-e7f5eb32a606 (stormpump@82a5cea) posted on #280;
  `shipped` (closes on server8's install). #172 closed (recipes verified; platform = stormcentral#78).
- Also 10-05: #139 closed (stormstorage answers on 11.80); ABSENT default dropped (stormrdp/stormcluster start).

### 00000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #278 (P1): stormcluster CRDs + identity

- c2044fe: 81-cluster-storm-io-crd.yaml (stormcluster 41ae6a5), 87-stormcluster.yaml (SA + ClusterRole), sa-token mint
  in the apiserver golden; registry entry kube.token_file set. Stage PASS; apiserver cfcbc725e164, stormcluster
  951da6bbe26d. `shipped` (live check = master's install).

### 0000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #52 (P3): builds on disposable VMs

- stormcentral#107 closed (SC_BUILD_VM=1). Tried: 409 "no build VM template". Filed stormcentral#417 (P2, bake once
  on F43, record it, prove a job, make default). #52 --after it; re-run `SC_BUILD_VM=1 sc-build` then close.

### 000000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #273 (P1): prototype forge on server8

- Owner: forge on by default in every SNO, no modifications. Not implemented in stormblock (#272 = API only; a baked
  [nvmeof] would 409 the off switch). Filed stormblock#287 (P1, default on unless persisted off) and stormcentral#416
  (P1, second forge target: build/compose/boot/measure, auth to server8's engine). stormcos builds nothing; #273
  --after both. Install of server8 = master.

### 00000000000000000000000000000000000000000000000000000000000. 2026-10-05 — P0s from the master: #171 B, #261 coredns loop

- #261 reopened: coredns "Loop (127.0.0.1->127.0.0.1:53)" = stormcoredns's loop plugin counting its own retried probe
  (no reply in 2 s because the flowsdn edition had no masquerade) → stormcoredns#18 (P0). stormcos: masquerade
  DaemonSet network-flowsdn/63-flowsdn-masquerade.yaml (nft from the flowsdn golden, 10.0.0.0/8 off-node).
- #171 B: flowsdn golden = GNU agent --features kubernetes + Fedora OpenSSL 3.5.8 pair fetched (box's 3.5.4 not in
  repos), runtime closure 44 files/15 RPMs (runtime-rpms.txt), nft; manifests-kubernetes. Stage PASS (agent and nft
  start in own root). Doing: apiserver stage + goldens flowsdn, rustkube-apiserver; then tell the master on #261.
  Not done: arm64, live Kubernetes HTTPS (master's install).
  **10-05:** goldens flowsdn 4e9e3f0bc876, apiserver 4f41518ea7f0 (flowsdn flavor 9 manifests); picks on #261; #171
  and #261 `shipped` (close on the master's install).

### 0000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #254 (P1): module images split

- modsplit.py (core keeps what it depends on), one depmod, links extra/{gpu,wireless} + firmware dirs to
  /usr/lib/kernel-{gpu,wireless}; gpu/misc goldens = modules/ + firmware/; server image.toml drops gpu/misc.
  Verify: stage modules gpu misc at 7.2.8 (sizes before/after). Left: laptop image spec (no laptop edition yet), node
  pulling an optional image from tier 2 and mounting it day 2 (filing), flow-over timing.
  **Closed 10-05:** PASS at 3bf81c5; core 171M→116M, device 527M→268M; goldens *-eeb6fc0434f2 (#223/#224); initramfs
  blob-fc077c7340bf6686 builds against it. Follow-ups #276 (P2).

### 000000000000000000000000000000000000000000000000000000000. 2026-10-05 — #129 (P0): VM images from forge

- vmimages by default: done (#147). SBREGISTRY_MEDIA_MIRRORS dropped: the operator asks the forge itself
  (vmcloud-image-operator#29, golden-vmimages-682e768bc6af, #124). Forge (old sbregistry, holds nothing): filed
  stormcentral#410 (P0). Per-node mode: vmcloud-image-operator#18. #129 --after stormcentral#410, vco#29.

### 00000000000000000000000000000000000000000000000000000000. 2026-10-05 — #264/#265 (P0, master): flowsdn working

- #264 **closed**: flowsdn golden carries flowsdn's deploy/stormcos/manifests (one file), apiserver links 60-flowsdn.yaml
  via /pallets/flowsdn; stormcos copy + BPF build removed. golden-flowsdn-26c1f90b5d46, golden-rustkube-apiserver-
  6c97c9197f5e, stormpump b82b55eca24b: master told on #261 to compose/test the flowsdn flavor.
- #265 **owner 10-05: no kube-proxy**, flowsdn's own service handling (flowsdn#292); kube-proxy DS + iptables-nft reverted.
  (Was: kube-proxy DaemonSet (flowsdn only, network-flowsdn/65-kube-proxy.yaml, image fedora, ip_forward + masquerade),
  fedora + iptables-nft (d1159e6). Agreed on flowsdn#292. Waits on rustkube-node#145 (P0, TLS+token) and
  stormcentral#379 (P0, fedora stage inputs). Then stage fedora-base+fedora, master retests kube-dns.
- #261 10-05: 11.80-flowsdn was composed with the pre-#264 goldens (flowsdn 600aa332b66d, apiserver 78b0da695e16).
  Told master: compose with flowsdn 84a7153fcfd0 (flowsdn@26b7aea, egress fix) + apiserver 6c97c9197f5e. Closes on
  the master's pod-network result.
- 10-05 later: kube-proxy reverted (6e21cbe), apiserver golden-rustkube-apiserver-1d821b26e89f posted on #261 for the
  master. #265 --after flowsdn#292; rustkube-node#145 → P3; stormcentral#379 → P1 (still blocks #256).
- **#261 closed 10-05:** 11.81-flowsdn container probe passed 0.2 s on pvetest1 (flowsdn Running, no cilium objects).
  coredns loop there likely kube-proxy DNAT (removed since); reopen as new issue if it recurs without kube-proxy.

### 0000000000000000000000000000000000000000000000000000000. 2026-10-04 — #261 (P0): flowsdn flavor has no pod network

- stormcentral stages the apiserver only as cilium, so per-edition manifests can't live in edition-built goldens.
  Done 8b6e3c4: manifests.d links via /pallets/<net>/../.. (resolve only where that network is mounted; the applier
  follows links via is_file); apiserver mounts /pallets ro; deploy/manifests/flowsdn/ (ns, SA, config, conflist, DS
  with a busybox init installing CNI); flowsdn golden builds local-delivery BPF (nightly from flowsdn-bpf's toolchain
  file, bpf-linker 0.11.1 release sha-checked, on the build drive). Verifying: stage stormpump+apiserver,
  EDITION=flowsdn flowsdn; then goldens (platform #361 permitting); master installs 11.x-flowsdn on pvetest2.
  Follow-ups: Services (no kube-proxy in flowsdn), multi-node pools (flowsdn#291).
  **10-04:** both stages PASS (16 vs 10 manifests; BPF 176888 B). golden-flowsdn-8fb35b2eb1d7 (#255). stormpump +
  apiserver goldens fail on stormcentral#361; #261 --after it. Auto-filed #262/#263 closed (my intermediate runs).
  **flowsdn moved (10-04 ~03Z):** the agent embeds its BPF object (`bpf-object` optional), adds `egress: fib|stack`, and
  flowsdn ships a CNI installer (00-flowsdn.conflist + loopback, HOST_PREFIX). When #361 clears: restage flowsdn at head,
  consider its installer in place of the busybox copy (and loopback), and egress=stack for Services via the host.

### 000000000000000000000000000000000000000000000000000000. 2026-10-04 — #171 (P1): flowsdn + Fedora OpenSSL

- A (now): build only -p flowsdn-agent -p flowsdn-cni for musl (COMPONENTS 5th field); harness EDITION= + flowsdn check.
  Verify `EDITION=flowsdn ONLY=flowsdn` stage. B (glibc agent + Fedora openssl-libs closure, providers, crypto-policy,
  CA trust, RPM provenance, x86_64+arm64 startup and k8s HTTPS) needs an agent that links flowsdn-k8s: flowsdn main is
  still 14a8b6d (09-28) and does not. B queued after flowsdn#291.
  **Done A 10-04:** sc-build PASS (both static), golden-flowsdn-2773cb4931dd (#255). #171 --after flowsdn#291.

### 00000000000000000000000000000000000000000000000000000. 2026-10-04 — #253 (P1): image/container, not golden/CoW

- stormcos's share: user-facing docs reworded, docs/GLOSSARY.md, user-words.sh guard. Children: stormcentral#370,
  stormconsole#70 (done)/#79, stormblock-registry#65, stormupdate#5; storminstall's TUI says neither.
  **Closed 10-04:** sc-build user-words PASS at 8a77ec8.

### 0000000000000000000000000000000000000000000000000000. 2026-10-04 — #82 (P1): install-config.yaml

- Shape settled (owner 09-29; storminstall's install-config crate; ESP slot). stormcos: docs/INSTALL-CONFIG.md +
  CLUSTER.md fix (1d4a5ad). Raised stormbootx#79 (carry to /state/config, EFI-var suggestion) and stormpump#78 (apply)
  to P1; owner-later removed. #82 --after both; closes on a storminstall-ISO node with its key, name and token.
  **10-04:** stormbootx#79 (v0.15.0, EFI-var chunks) and stormpump#78 (golden-stormpump-3ddaf59e1c31) done. Doing
  #256: nodestate=/state ro into fedora + apiserver, sshd AuthorizedKeysFile; stage stormpump+fedora. Left: stormblock#275
  (initramfs copy), rustkube#188, stormblock-registry#67, stormimds#14.
  **#256:** harness PASS (ONLY=stormpump; fedora is platform-only, auto-filed #257 closed). Goldens failed 2/2 on
  stormcentral#361. #256 --after #361; #82 --after stormblock#275, rustkube#188, #256.
  **10-05:** 7333dd7 `--token-auth-file /state/config/token-auth.csv`; stage PASS; golden-fedora/rustkube-apiserver-
  fe7de48d54eb. Registry pull secret left: #256 --after stormblock-registry#67.

### 000000000000000000000000000000000000000000000000000. 2026-10-03 — #250 (P1): storage security model

- stormcos ships `storage-admin`/`storage-viewer` ClusterRoles over storage.storm.io (47-storage-rbac.yaml, in the
  apiserver golden's manifests.d), test storage-rbac.sh, SECURITY.md section. Children: stormdrive#45, stormraid#8,
  stormblock#274 (new), stormconsole#82 (new). Doing: sc-build test + `ONLY=rustkube-apiserver` stage (manifest
  baked), apiserver golden; close #250 for stormcos's share? No — stays open until the children land (enforcement).
  **10-04:** sc-build PASS at afd2683 (storage-rbac + apiserver stage, role baked). Golden stage failed 2/2 on
  stormcentral#361. #250 --after #361 and the four children.

### 00000000000000000000000000000000000000000000000000. 2026-10-03 — #246 (P0): no initramfs past stormblock 7eaa520

- Reproduced (`component initramfs --commit 71785d4`): golden-modules-9eb040a2f140 has lib/modules/7.2.8-200.fc44.x86_64/kernel
  but **no modules.dep** there. A harness stage at 7.2.8 (bcee735) builds a golden that has it and builds an
  initramfs from it. bcee735: the recipe refuses a modules golden without lib/modules/<kver>/modules.dep(.bin),
  the harness checks the exact path. Doing: `component stage modules gpu misc` (tmp/stage246.log), then
  `component initramfs --commit 71785d4`.
  **10-03:** harness PASS (modules.dep at the exact path; an initramfs builds). stormcentral's stage dies 2/2 at
  `sync … Link has been severed` on the output device (stormcentral#361, P0, commented). #246 --after it.
  **Closed 10-05:** dev on 7.2.8 (#361 closed), golden-modules-170e6573915a; initramfs blob-da8964d0160d0fbc built at
  stormblock f697c28. Now unblocked too: #261/#250/#256 goldens (restage).

### 0000000000000000000000000000000000000000000000000. 2026-10-03 — #38 (P1): node lifecycle API — waiting on the owner

- Shape pinned by stormcluster docs/api.md (GET /api/v1/cluster; POST seed/join/promote/demote/leave). PID 1 half
  filed: stormpump#88 (P1, role-chosen start lines at boot + runtime start/stop of a boot.d spec; also serves
  #187/#245). Asked where the service lives: (A) stormcluster's node-local half (rec.), (B) new node service,
  (C) stormpump. stormcos then: unit/mounts (/state rw), start-line roles, stage check.
  **Owner 10-03:** stormcluster, and the API is Kubernetes CRs (sc is the CLI). Filed stormcluster#12 (P1); sc#19
  told; CLUSTER.md updated. #38 --after stormcluster#12, stormpump#88.

### 000000000000000000000000000000000000000000000000. 2026-10-03 — #245 (P2): network type per node, design only

- docs/NETWORK-TYPE.md: yes, feasible; flavors differ only in network goldens/mounts; flowsdn flavor not a working
  network yet (#145, flowsdn#296); +64 MiB / +1.26 GiB; order: flowsdn works → stormblock#262 → selection
  (stormd ${NETWORK_TYPE}, rustkube manifests dir, #82, stormcluster) → collapse flavors. Owner's go/no-go asked.
  **Owner 10-03:** flowsdn first as its own build, then the switch; also VLAN mode (#248) and multi-NIC (#249).
  stormcentral#367 (P1, nightly + bpf-linker on the build box). flowsdn#296 un-parked. stormcos side of the flowsdn
  flavor = #145 (BPF object in the golden, CNI plugin into host /opt/cni/bin, flowsdn manifests instead of Cilium's
  in the flowsdn apiserver golden) after stormcentral#367 and flowsdn#296. #245 --after #145.

### 00000000000000000000000000000000000000000000000. 2026-10-03 — #187 (P1, new forge on pve): waiting on the owner

- Gates open: pvetest1 passed 11.73; stormblock#206 done (adopt-ublk serves NVMe/TCP + boot claims when its
  `--config` has `[nvmeof]`; golden-stormblock-5807b18e63ac). Asked on #187 (needs-owner): how a node becomes a
  forge — (A) node manifest `[node] roles=["forge"]` in /state/config/stormcos.toml (rec.), (B) stormcluster role,
  (C) boothost/install-config; and the forge's disks — (a) system slab on SSD/NVMe + data slab on sas-lvm-thin
  (rec., master's too), (b) NVMe cache, (c) RAID10, (d) bitmap off-array. Then: role units/config + stage
  check, stormpump/minismbd goldens, docs/FORGE.md. VM, rebuild, cutover = master/stormcentral.
  **10-03 owner answered:** first node installed from ISO = the site's forge (optional, 1–2 nodes, sno, master
  registry + BMC controller, still a full node); stormraid settles fsync. No wrapper in the stormblock unit (new
  mount targets would break new-stormpump/old-stormblock pairing). Filed stormblock#272 (forge settings per node in
  the engine, P1) and storminstall#7 (install-config marks the forge, P1); docs/FORGE.md table. #187 --after
  stormblock#272, storminstall#7, #82, stormblock#262.

### 0000000000000000000000000000000000000000000000. 2026-10-03 — #242 (P2): fastetcd metrics off the node

- fastetcd's flag is `--listen-metrics-url <host:port>` (singular, default 127.0.0.1:2381; serves only `/metrics`
  and `/`). Doing: `0.0.0.0:2381` in the fastetcd golden (keeps ironprom-node.yml's loopback target), stage
  check runs the staged binary in a netns with a dummy node address, docs; then `component stage fastetcd`.
  **Done 10-03:** fbd2daf, stage PASS (236 lines on node addr + loopback, /v3/kv/range 404), golden-fastetcd-66ef799cfe64
  (#160); `shipped` (closes with the release).

### 000000000000000000000000000000000000000000000. 2026-10-02 — #236 (P0): 11.68 mounted nothing

- **Cause (Dell's 11.68 SOL capture):** `EFI stub: ERROR: Command line is too long: truncated to 137
  bytes`. x86's COMMAND_LINE_SIZE is 2048; the composed cmdline was 2208 bytes (2155 since stormcluster,
  78fd012; 2046 before). The stub cut at the last word that fit, so `rd.stormblock.mount=` went entirely:
  no pallet, data, logs or modules volume mounted, and every workload failed. No release with 78fd012+
  ever booted (11.65 was older).
- **Doing:** cmdline mount paths `/p/<n>`, `/d/<n>`, `/l/<n>` (stormpump root carries `p d l` and
  relative symlinks `pallets→p data→d logs→l`, so every manifest path is unchanged) → 1959 bytes.
  compose refuses a cmdline over 2047; `deploy/test/cmdline-fits.sh` checks every edition and that each
  mount path is one a manifest uses. Durable fix filed on stormblock (mount list off the cmdline):
  stormuefi ≥0.8 appends ~107 bytes, and the next component's three mounts would not fit.
  **Done 10-02:** fc9ad7a + ab4bbc0; sc-build PASS (cmdline-fits, add-component, `ONLY=stormpump` stage: 18 start
  lines all mounted). stormblock#262 (P1) for the durable fix. golden-stormpump-87b67ffafa8e (#136); diagnosis + compose diff on #236; `shipped`. Closes on the master's install of server3/Dell/pvetest1.

### 00000000000000000000000000000000000000000000. 2026-10-02 — consistency pass #2 (#65): docs since 09-25

- 357 docs / 56 repos, 6 read-only audits (notes in tmp/c65b). Filed 36 (P2: stormcluster#7, irondirectory-operator#5/#6,
  #215 LB pool, stormcentral#273 boot_key, stormblock-registry#61, stormdrive#43, rocketsmbd-operator#4, stormvm#70,
  stormblock#254, stormblock-csi#36, flowsdn#309, #214 own docs, fastetcd#81, rustkube-node#123, nextnfs#100,
  stormcast#9) + 14 comments; summary on #65. #214 and #215 are ours.

### 0000000000000000000000000000000000000000000. 2026-10-02 — open-issue validation pass (124 issues)

- Closed 11: #142, #188, #190, #194 (fixed); #133, #153, #185 (obsolete); #202, #203, #204 (decided, the
  work is in #62/#76/#92); #155 (dup of #199). #135 was closed by mistake and reopened (closes with a published release).
  28 release requests left to the release train (11.50 is the newest published). The rest are prioritised.

### 000000000000000000000000000000000000000000. 2026-10-02 — docs refreshed from the code since 09-25

- README/BOOT/CLUSTER/SECURITY/SECRETS/METRICS/goldens/ADDING-A-COMPONENT/test README brought to the code
  (stormcluster, boot.d units, modules, per-service stormd ports, profiles). Filed stormcluster#5 (P2, :9102
  plaintext + anonymous writes). Storage spec vs its boot.d is #77 (already open).

### 00000000000000000000000000000000000000000. 2026-10-01 — test/performance crawl since 10-01 (third pass)

- No new Performance samples (last 09-30, 11.56) and no component test runs since 09-28; no CI runs anywhere since
  10-01 (Actions off, #206/#126). Install results: server8 11.58 preflight (no boot intents) = stormblock#235.
  Filed: stormbootx#78 (P1, server1 11.58 no claim in 600 s, 0.10.0 normal media silent after `target`),
  stormcentral#251 (P2, server3 11.57 install lost to a stormcentral restart).

### 0000000000000000000000000000000000. 2026-10-01 — test/performance crawl since 09-25 (second pass)

- Everything current already tracked by the 00:09Z pass: #205 (P1, 11.56 workloads never all Ready), #165 (P0 vm_start),
  stormcentral#232/#139/#155/#154, stormbootx#33/#37/#55 (server1), #206/#126 (stormcos CI, Actions disabled).
  New: rocketsmbd#50 (P2, weekly Fuzz never compiles since >=07-26). Resolved, not filed: 11.50/11.51 boot +12-23%
  (gone at 11.54), container_start 75.8 s at 11.54 (1.6 s at 11.56).

### 000000000000000000000000000000000000000000. 2026-10-02 — #140 nextnfs/nfsop: registered; image waits

- stormcentral 699a548 registered both (optional). Image members wait on stormcentral#86 (P0), #81 (optional
  goldens dropped), #93 (nfsop :9098 clash) and stormcos-options#3 (operator run shape, owner). Queued after them.

### 00000000000000000000000000000000000000000. 2026-10-02 — #231 (P0): /var/lib/kubelet and /var/log/pods on the 60 MiB root

- Both are directories on the host root, a clone of the stormpump golden (32M, kind ro, no journal), so every pod's
  logs and volumes fill it and persist across boots from disk (server3 11.65: DiskPressure, ENOSPC for every new pod).
  Doing: blank goldens kubelet-data (data slab) and pod-logs (system slab), mounted by the initramfs at
  /var/lib/kubelet and /var/log/pods via image.toml's cmdline. New image members ship only once stormcentral#86 lands.
  **Done 10-02:** 832b627 (+ harness a3b2477); stage PASS; golden-kubelet-data/pod-logs-608da9a707d4 (#234/#235).
  stormcentral#86 raised to P0 and proposed (approved); #231 --after it.

### 0000000000000000000000000000000000000000. 2026-10-02 — #199 (P1): staged kernel fetch fails since 09-28

- Two causes, reproduced on dev: (1) in stage mode dnf runs as uid 0 in a user namespace and exits 1 on
  "Cannot open log file … /var/log/dnf5.log" (the error was sent to /dev/null); (2) the build box is F43 and its rpm
  keyring has no F44 key, so `rpm -K` says SIGNATURES NOT OK for every fc44 kernel. Doing: `--setopt=logdir` on
  the build's drive; verify with `rpmkeys --dbpath <private>` + that release's key from fedora-gpg-keys; keep dnf's
  stderr. Then stage modules gpu misc at the kernel stormcentral picks.
  **Done, closed 10-02:** d1f4c5c + d2a89d0 (also: staged fetch wrote to /build/stormcos); stage PASS at 7.2.8;
  golden-modules/gpu/misc-9eb040a2f140 (7.2.8-200.fc44).

### 000000000000000000000000000000000000000. 2026-10-02 — #217 (P1): stormcluster/stormrdp Failed on 11.61 (server1)

- Cause (server1's own log via :9094): stormpump "failed while entering the root (errno 2)": 11.61 (base 11.50) carries
  neither golden, because compose reads image.toml at the base's commit (stormcentral#86), while its stormpump starts both.
  Doing: stage builds default ABSENT to "stormrdp stormcluster" until #86 (explicit ABSENT= overrides); stage check;
  stormpump golden; file stormpump: an empty root = "not carried", not a restart loop.
  **Done 10-02:** 9ad0a98; stage PASS both ways; golden-stormpump-e39828416828 (#136); stormpump#82 (P2); note on
  stormcentral#86 to drop the default. Blade install to verify = master.

### 00000000000000000000000000000000000000. 2026-10-01 — #54 decided: pod identity = built-in SA token

- Owner: pods' built-in API access, as OpenShift. Filed rustkube#182 (P2, pod-bound tokens + TokenReview pod),
  rustkube-node#122 (P3, bound token request + metadata via Bearer token). #54 --after those + rkn#119.

### 0000000000000000000000000000000000000. 2026-10-01 — #49 sectionsystems: owner chose its own operator

- Owner 10-01: a service/operator, automatic, no hand-run. v1 spec posted on #49. Waiting on the owner to create
  glennswest/sectionsystems (as for stormcluster); then project + component + node unit (like #210).
  **10-02:** owner said "Yes all acceptable" (own component). Creating the repo from this session was refused by the
  permission check; needs the owner to create glennswest/sectionsystems (private, like the others) or allow it.

### 000000000000000000000000000000000000. 2026-10-01 — #47 join: owner answered; stormcluster drives it

- Owner 10-01: a new cluster operator (stormcluster) assigns roles and tells nodes to join, both ways; masters
  talk to masters; nothing changes unless the masters agree. Doing now: #210 (stormcluster on every profile:
  service unit, start line beside stormdrive, /data/stormcert + /etc/stormcos/release + build-manifest ro,
  host networking), stage check, stormpump golden. Q1 (worker endpoint: stormcluster endpoint.mode master|vip)
  is not answered: re-asked narrowly on #47. Node role switching is #38.
  **Done 10-01:** 78fd012 (stormcluster unit/start/goldens), b383342 (generator default); stage PASS sno+bastion;
  golden-stormpump-b5885e9662cd (#136). #210 commented (needs stormcentral#86 for members). #47 needs-owner on endpoint.mode.
  **10-02:** owner decided: stormlb VIP + one join API on the master (stormcluster), clients console/sc/storminstall.
  Filed sc#19, storminstall#3; spec on #38 (node API). #47 --after stormcluster#1, stormlb#16, #38, stormcert#37, stormcentral#86.

### 00000000000000000000000000000000000. 2026-10-01 — #213 (P1): clock from NTP early, RTC written back

- stormpump has no unit ordering, so the step before stormcert/fastetcd belongs in stormblock's initramfs
  (synchronous, knows DHCP opt 42): filing there. stormcos half, doing: deploy/node/timesync.sh run by
  00-timesync — build-date floor (warn loudly), servers from /run/ntp-servers (DHCP opt 42) then the fixed
  list, busybox ntpd -n -S hook: on step log "clock stepped by N s", and write the RTC (hwclock -w -u) on
  step/stratum/every 11 min. Test with a stub busybox; stage check; stormpump golden.
  **Done 10-01:** 63e9635, timesync.sh + stage PASS, golden-stormpump-9f6a5e119c7a (#136, also #211). stormblock#251
  (P1) for the initramfs step; #213 queued behind it. Power-pull test = master.
  **10-01 later:** stormblock#251 and stormbootx#77 closed; initramfs blob-94e089eaf1dcb4ee (stormblock@0e94c0d,
  7.2.5-100.fc43). Left: a release with it + the stormpump golden, and the master's power-pull test.

### 0000000000000000000000000000000000. 2026-10-01 — #211 (P0, owner's #1): ConnectX-3 port never comes up

- mlx4_en has no modalias, so only mlx4_core loads. Doing: `mlx4_en` in the stormpump golden's
  `/etc/modules-load.d/stormcos.conf` (stormpump loads it via finit_module + modules.dep), a stage check,
  `component stage stormpump`. Initramfs half: stormblock#250. stormpump brings up only NICs the node
  manifest names, so "present and reporting link" without a manifest entry is a stormpump change (filing).
  **Done 10-01:** dedabce, stage PASS, golden-stormpump-f34ee8a1d779 (#136). stormpump#73 (P0) for link-up;
  uplink shape asked on #211 (needs-owner; recommended DHCP via server7b reservation). Hardware check = master.

### 000000000000000000000000000000000. 2026-09-30 — comment mining (164 issues, ~390 comments)

- New: #199 (P1 staged kernel fetch), #200 (P1 console anonymous admin), #201, rustkube#176, stormpump#70,
  stormcentral#229/#230/#231, nextnfs-operator#8. Decide: #202, #203, #204; stormblock#156/#158 labelled.
  17 additions on existing issues (#188, #190, #185, #142, #139 can close).
  Second pass (00:30Z, comments since the first): only stormcentral#235 (P3, stage retried on every commit).

### 00000000000000000000000000000000. 2026-09-30 — open-issue validation pass

- Closed 26 (pre-pivot #1-#24 obsolete; #3/#7/#12/#16/#26/#27/#39/#40 done; #29 dup of #28). Prioritised the rest.

### 0000000000000000000000000000000. 2026-09-30 — docs refreshed from code (#196 closed); consistency pass (#65)

- README rewritten (history in docs/history/2026-08-readme.md); goldens/STORAGE/FORGE/RUNTIME/ARCHITECTURE/BOOT/
  CLUSTER current. #197 (dm-verity, P3). Consistency pass: 7 read-only audits, findings in tmp/audit-findings.md,
  **Filed 09-30:** 25 issues + 4 existing updated; summary on #65. P1: network-operator#21, stormcentral#226, #72, #93.

### 000000000000000000000000000000. 2026-09-30 — #80 closed: CRD table split exists/design; stormipmi one-node caveat

### 00000000000000000000000000000. 2026-09-30 — #79 closed: stale references fixed; README rewrite is #196 (P2)

### 0000000000000000000000000000. 2026-09-30 — #41 closed: PVCs are the built-in stormblock class, docs fixed

### 000000000000000000000000000. 2026-09-30 — #43: adding a component — doc current, generator tested

- Doc refreshed (sc-build, stormcentral component add/build, stage stormpump, #86 caveat, no line numbers);
  test-add-component.py defaults to this repo; 35 passed locally.

### 00000000000000000000000000. 2026-09-30 — #44: identity-survives.sh for the reinstall check

- record/compare through the APIs (CA fp, old SA token via TokenReview, control ConfigMap, slabs). The reinstall
  itself (ordinary install over a running node, not a wipe) is the master's; tie-in stormcentral#225.

### 0000000000000000000000000. 2026-09-30 — #45: build-time half fixed; runtime check is #49

- 11.50: binary/golden/initramfs all stormblock@e00a1b0 (INITRD_PROV). sc verify = front to #49's verifier.
  Proposed --after #49 (waiting on the owner).

### 000000000000000000000000. 2026-09-30 — #46 closed: VMs are keyed (boothost/pvetest1)

- BOOT.md rewritten for today's keying (media tag → DNS name → boothost/default by MAC → serial). microdns#14
  noted: stormbootx assumes opt 12, which microdns never sends.

### 00000000000000000000000. 2026-09-30 — #47 (join): waiting on the owner

- Asked: (1) joined node's apiserver: stormlb VIP (rec.) / list / one master; (2) role+cluster: stormcos.toml
  [cluster] (rec.) / boothost-keyed record / with #82. stormcert has csr/verify-pin/adopt/leave; open
  stormcert#37 (post-adopt serving/client/renew), #15.

### 0000000000000000000000. 2026-09-30 — #48 closed: data slab last and growable (11.34); enrol by API

- Auto-enrol policy filed as stormdrive#42 (P3, opt-in). Media errors → Warning in stormdrive's monitor.

### 000000000000000000000. 2026-09-30 — #187 (new forge on pve): gated

- Gate: pvetest1 installs a release (11.56 failed; #188 open). stormcos's share = forge roles as optional parts of
  the normal image, after stormblock#206 (engine forge mode); recommended a declared role in stormcos.toml read by
  stormpump. The VM, rebuild and cutover are the master's/stormcentral's. Proposed --after #188, stormblock#206.

### 00000000000000000000. 2026-09-30 — #49 (sectionsystems): waiting on the owner

- Asked: its own repo/component (recommended) vs a stormcos crate in the stormpump golden. Found: manifest golden
  digests are whole-device sha256 (read the ro clone's ublk device); blank data goldens can't be verified; the
  engine has no digest endpoint; processes/events need host /proc and a node identity (#76). Nothing built.

### 0000000000000000000. 2026-09-30 — #50: the churn test is stormcos_qa's long suite (never run yet)

- VM + container waves with drain and per-drain census (fails at first growth). Gaps filed stormcos_qa#36 (slab
  space, engine memory, seed Secret). #50 proposed --after stormcos_qa#16 and #17.

### 000000000000000000. 2026-09-30 — #51 closed: system tests = stormcos_qa suites + stormcentral runner

- Gaps filed: stormcos_qa#34 (P1 smoke: nodes Ready, kube-system pods Running), #35 (P2 pod DNS + Service),
  stormcentral#225 (P2 release swap N→N+1→N, claim survives power cycle). Rest mapped on #51.

### 00000000000000000. 2026-09-30 — #52: build VMs from a buildbox golden — owned elsewhere

- App+db = stormcentral; per-build drive (owner 09-28) covers "nothing kept"; golden = buildbox2 (#2/#3 P0,
  #6, #7); VM builds = stormcentral#107. Filed buildbox2#8 (byte-for-byte VM vs dev), comments on
  stormcentral#60 (disagreeing pins) and #221 (buildbox version). #52 proposed --after stormcentral#107.

### 0000000000000000. 2026-09-30 — #53 closed: the CI/CD system is stormcentral

- Mapped each requirement to stormcentral; gaps filed there: #221 toolchain (P3), #222 tests gate a golden (P2),
  #223 regressions as a query (P2), #224 release lines (P3); already tracked #15/#60 pins, #181 nightlies.

### 000000000000000. 2026-09-30 — #191, #55, #54 (three at once)

- **#191 (P1, node name from DHCP):** not stormcos code. stormblock's initramfs already does opt 12 → forward-
  confirmed PTR → storm-<mac>; microdns never sends opt 12 (microdns#14, no session there), and the PTR step is
  skipped silently when the lease has no DNS server (g16 pool shows dns null). Filed stormblock#238 (P1:
  log why, send name opt 12/81, FQDN). #191 proposed --after stormblock#238. Dell unreachable 09-30.
- **#55 closed** as superseded by the owner's test standard (runner = stormcentral `test run`; stormvm already
  on test/). stormvm#68 (P3) retires its qa/.
- **#54 (metadata at scale): waiting on the owner** (host-network identity: projected SA token recommended /
  unix socket / refuse). Most of the rule is already in rustkube-node's instance_at; the rest filed as
  rustkube-node#119 (P3: index by address, per-machine reconcile, answer only where the object places it).

### 00000000000000. 2026-09-30 — #56: compose refuses an unasked kernel change

- compose-release.py compares the build's kernel with the newest earlier release's (manifest `vmlinuz`
  entry) and refuses a difference without `--kernel <v>`; drops the duplicate spec-labelled `kernel`
  manifest entry. deploy/test/kernel-move.sh. forge's manifests: 11.28 6.17.1, 11.29 7.2.5, 11.30 6.17.1,
  11.31 7.2.5. stormcentral's compose moves kernels only by explicit kernel picks, already consistent.
  **Done, closed 09-30** (13d2247): kernel-move.sh PASS on dev.

### 0000000000000. 2026-09-30 — #57: kernel pallet labelled from its kernel

- compose-release.py derives a kernel pallet's version_label from manifest.tsv's `kernel <uname -r>` row and
  refuses a spec label that disagrees; image.toml/image-storage.toml drop kernel1's stale 6.17.1 label.
  deploy/test/pallet-label.sh. stormcentral's compose (today's releases) copies image.toml's label:
  stormcentral#219 (P2). #57 proposed --after it.

### 000000000000. 2026-09-30 — #66: no /bin/ps link to stormd in stormdbase goldens

- `ps` is not a stormd applet: /bin/ps starts a second supervisor (spawns the start order, orphans it on
  the bind failure, stormd#23). Doing: STORMD_APPLETS from `$STORMD_STATIC --list-commands` at build time
  (exits before any startup), stage-build.sh checks every link is an applet and no ps; stage run;
  stormcentral's goldens.rs APPLETS copy (service goldens) filed there.
  **Done, closed 09-30** (1af257b): stage PASS (63 links, no ps); control-plane goldens *-0c9e35e65ee5
  (#161-#163). fastetcd not restaged: stormcentral#218 (P1, exported leftover after a restart). Service
  goldens: stormcentral#17.

### 00000000000. 2026-09-30 — #89: the release scripts send forge's engine token

- Part 1 (the node's token) done under #104/#94: every engine caller mounts /run/stormblock ro with
  STORMBLOCK_TOKEN_FILE. Admin token for DELETE is rustkube-node#105 (theirs).
- Part 2, doing: compose-release.py (and boothost.py through it), publish-to-forge.sh, build-goldens.sh
  gv_api, which-release.py, release-notes.py send `Authorization: Bearer` found the way stormblock's CLI
  finds it ($STORMBLOCK_API_TOKEN, $STORMBLOCK_TOKEN_FILE, /etc/stormblock/api_token,
  /var/lib/stormblock/api_token); none found → no header (forge is still open, 200 on /volumes 09-30).
  Test: deploy/test/engine-token.sh against a stand-in engine that requires the bearer.
  **Done, closed 09-30** (c56a6cf): engine-token.sh + esp-fat + boot-ok PASS, stormpump stage PASS.

### 0000000000. 2026-09-30 — #78: liveness for kube-controller-manager and kube-scheduler

- rustkube serves `/healthz` ("ok") + `/metrics` over plain HTTP on 0.0.0.0:10257 / :10259
  (apimachinery::metrics::serve). Doing: `[process.liveness]` http on 127.0.0.1:10257/10259 in both
  goldens, fix the "listen on nothing" comments, stage-build.sh checks it, stage run
  `ONLY="rustkube-controller-manager rustkube-scheduler"`, then component stage. Scraping already
  in deploy/metrics/ironprom-node.yml. If rustkube#90 moves them to TLS, the probe follows.
  **Done, closed 09-30:** stage PASS at 3ccd691 (config + the binaries answer /healthz), goldens
  *-019979bab303, release requests #162/#163. First stage flaked on the stormd input (stormcentral#217).

### 000000000. 2026-09-30 — #30 (installed-version marker): waiting on the owner

- Since stormbootx#19 (boot intent, stormblock#148) nothing decides a boot from it, and #130's boot-ok marks
  the booted pallet successful in the GPT. Asked the owner on #30: close as superseded (recommended), P3
  informational, or keep as written. `needs-owner` set. Nothing built.

### 00000000. 2026-09-30 — #188 (P0, owner): the release ESP as FAT16

- compose-release.py formats the ESP `mkfs.vfat -F 32` on a 4K volume: 16,384 clusters, which the FAT
  spec reads as FAT16, so OVMF and stormbootx find no root dir. Fix: pick the FAT type by cluster count
  at 4K sectors (64 MiB → `-F 16 -S 4096`), a new volume name so the base's bad `esp-<hash>` is not
  reused, a BPB check after formatting, a test (`deploy/test/esp-fat.sh`). Composing the new base is the
  master's; say so on #188.
  **Done 09-30** (a60b71e, 659321a, 50f9fad): esp-fat.sh PASS on dev (64M → FAT16, 16,363 clusters, fsck
  clean; old -F 32 refused). stormcentral's base import recomputes the old ESP name and would re-carry the
  bad ESP: stormcentral#216 (P0). #188 proposed --after it; then the master composes a base, retests pvetest1.
  **09-30 later:** stormcentral#216 closed (062d010: import reads the ESP from the base's disk, refuses the
  FAT32). stormcos side done; `stormcentral shipped` run; master-a2 messaged to compose + import a base and
  install pvetest1. Close #188 on the pvetest1 result.

### 0000000. 2026-09-28 — #130 (mark boot pallet successful): blocked on stormuefi#13 (P1)

- The node cannot tell which pallet stormuefi booted, and content matching is unsafe (same cmdline in
  every release). stormuefi#13 asks for `stormuefi.pallet=<GUID>` on the cmdline. After it: a boot.d
  one-shot after the health gate → `POST /api/v1/pallets/{GUID}/successful` with the engine token,
  a stage test, a stormpump golden, then stormuefi ≥0.7.1 in the ESP. Nothing builds build/esp today
  (manual, root on dev); file a stormcentral ESP-golden issue with that step. No hazard while 0.6.x ships.
  **09-29:** stormuefi#13 done in v0.8.0 (`stormuefi.pallet=`/`stormuefi.disk=` on /proc/cmdline). Doing
  now: a boot.d one-shot `boot-ok` (health gate → POST /api/v1/pallets/<GUID>/successful), a stage
  test that checks it, docs; then the stormcentral ESP-golden issue.
  **09-30:** boot-ok + docs pushed (2b23906..be718e0); `sc-build deploy/test/boot-ok.sh` PASS (6 cases).
  The stage check failed (#184): stage-build.sh predates stormcentral#128 (no tars; build-goldens asks
  `@@NEED` and waits for a mount at `$STAGE_OUT/<name>`). Doing now: stage-build.sh plays the platform
  (own user+mount namespace, bind-mounts each asked-for golden), checks read the directories; then
  `ONLY=stormpump` stage run, stormpump golden, ESP-golden issue on stormcentral.
  **Done 09-30:** harness fixed (f9972af, 9b85289; #184/#189 closed), `ONLY=stormpump` stage PASS at 9b85289
  (boot-ok unit + script checked), golden-stormpump-aab275f82f3d (release request #136), ESP golden filed
  as stormcentral#215 (P1). **Shipped 09-30** (comment on #130, `stormcentral shipped`): closes with the release.

### 000000. 2026-09-28 — #122 (registry ENOSPC): waiting on the owner's choice

- Cause: the registry's blob store and uploads live on `registry-data`, a 64 MiB blank
  (build-goldens.sh:5906). Options on #122: A) bigger blank + bigger data_slab (+~8 GB per image,
  and unshippable until blanks can be staged and stormcentral#86 is fixed); B) grow at boot through the
  engine's resize + resize2fs (recommended; needs stormblock to confirm a live grow reaches an
  attached ublk device); C) sbregistry creates its own blob volume. Asked the owner 09-28.

### 00000. 2026-09-28 — owner: a stormblock with stormblock#148 for the Dell

- Staged `golden-stormblock-dbfdc68551d9` (stormblock@7b8ded1: #148 intent v1 plus #209/#210), release
  request #168. The initramfs for 7b8ded1 cannot be recorded: `blob-bc028ef519f69b41 is sealed but
  unrecorded` (stormcentral#154, P1). After that fix: `stormcentral component initramfs --commit
  7b8ded1`, then #168 can be picked. The owner's CoW-clone redesign of #148 is not in it.

### 0000. 2026-09-28 — #165 (P0, owner): 11.51 install failed its VM probe

- 11.51's VM probe failed (`vm_start_ms` > 15 min). 11.51 lacks both #147 halves (stormpump from
  615f83a, vmimages from 2e03586). 11.51's install log and node logs are gone.
- 11.52 (11.50 + stormpump 10e9e574601b + vmimages f5e8c1f726e5) **never ran**: its install failed
  at the wipe (`ssh … No route to host`, 10:57 CDT). At 11:25 the BMC says on, but nothing answers
  (no ping, no ports). Power, reinstall and SOL are the master's.
- Checking 11.52 for consistency: its stormpump (stormcos 9b4b8d6) is the first to define and start
  stormrdp, while 11.52's spec (f2af020, stormcentral#86) has no stormrdp volume or boot mount.
  **Checked:** stormpump fails only that unit (retried, beacon `failed`); vmimages/stormvm start. Expect
  one failed (stormrdp) on 11.52. Nothing to change in stormcos. Waiting on the master: power-cycle +
  11.52 install. If `vm_start_ms` fails, read vmimages/stormvm/rustkube-node logs via :9094 logs plugin.
  **12:45:** node still on but unreachable; install needs ssh until stormcentral#142 (P0). Queued --after it.
  **13:25:** #142 closed 18:09Z; no install since. Asked master-55 directly to install 11.52.
  **13:30:** master holds it: stormcentral deploy of 585beca first, and the owner's C2NR0Q2 fix. Master messages when it starts.

### 000. 2026-09-28 — #42: retire crates/stormcos-compose

- Delete the crate (pre-pivot rspacefs/edition pipeline; nothing in deploy/, scripts/ or CI
  runs it), drop it and its only-used deps (stormblock, rspaced-oci, rspaced-pack) from the
  workspace, prune Cargo.lock to stormcos-manifest's graph, update ARCHITECTURE/RUNTIME/drivers
  docs. `editions/kubernetes.toml` stays (the CI runtime-only lint reads it; README calls it the
  stale plan). Verify with `sc-build` (`cargo build --locked && cargo test`), then close #42.
- **Done (ebe1e78):** sc-build `cargo build --locked --workspace && cargo test --locked --workspace`
  exit 0 (6 manifest tests). Left: a stale comment in `.github/workflows/ci.yml:42` naming the crate —
  the session token lacks `workflow` scope, so it needs a push by someone who has it.

### 00. 2026-09-27 evening — owner: #144 (P0) first; #64 parked at P2

- **#93 (PB/EB umbrella), 09-27:** docs/SCALE.md tracks every level. It stays open until the
  levels hold. Owner decisions: stormblock#156, #158 (via #192), stormcos#92.
- **#85 (cold power-on brings up only stormblock, 11.43): needs the master's captured cold
  power-on on a current release** (asked on #85, 09-27). Every boot since has been an install
  boot through the claim; 11.51 came up complete. Related: stormpump#54, stormd#16, stormbootx#11/#3.
- **#69 (stormrdp in the image), 09-27:** c9c8f74. Generator (`scripts/add-component.py`) plus
  the host /run and tier-0 mounts, the `sa-token` mint for kube-system/stormrdp, and
  86-stormrdp.yaml (tokenreviews only). Stage test running (tmp/stage69.log). stormcentral#114:
  its config's CA/token paths. Ships only once compose reads the current image.toml
  (stormcentral#86).
- **#92 (emulated PB drives), 09-27: waiting on stormblock#208 (P1, the emulated drive) and the
  owner's choice of where the 160 drives live** (C2NR0Q2's own engine / a second machine over
  NVMe-TCP / dev-only for now; recommended dev now, a blade later). Engine-level numbers so far:
  #91's tools/fs-scale, stormblock examples/metadata_footprint.
- **#91 (ext4 at PB scale), 09-27:** measuring first, as the issue says. `tools/fs-scale/` (own
  crate): mkfs.ext4.rs v3.0.0 format + fsck on a sparse in-memory device at 1T–1P (dev's /build is
  ext4, files stop at 16 TiB), plus mke2fs/e2fsck and mkfs.xfs/xfs_repair on sparse files to 16T.
  `sc-build 'tools/fs-scale/run.py'`; the table goes in docs/STORAGE.md and on #91. Mount/fill/
  snapshot need a node (#92). Raw block is rustkube-node#67. mkfs.ext4.rs has no bigalloc.
  **Measured 09-27 (e4f8a26, docs/STORAGE.md):** clean to 256 TiB at a 1 MiB ratio; default inode
  count wraps at 256 TiB (mkfs.ext4.rs#9 P1); 1 PiB OOM at 32 GiB (mkfs.ext4.rs#10 P2). Open: #92
  (mount/fill/snapshot on a node), rustkube-node#67, bigalloc, 1 PiB after #10.
  **09-28:** #10 fixed; re-measured at ac2479b: 256 TiB formats in 1.15 GiB, 1 PiB formats in
  154-169 s; 1 PiB fsck aborts on its 32 GiB block map (mkfs.ext4.rs#11 P2). bigalloc filed as
  mkfs.ext4.rs#12 (P3). Nothing forces XFS. Open for #92, rustkube-node#67, #11, #12.
- **#90 (bastion), 09-27:** research done. A node's `adopt-ublk` engine has no NVMe-oF target,
  no :3260/:4420 and no discovery, so it cannot answer boot claims as forge (stormblock
  README:33). stormipmi needs the apiserver (BareMetalHost CRs). minismbd is not a golden
  (stormcentral#98). **Done c7e4ea8:** `PROFILE=bastion` + docs/BASTION.md, stage check passed
  (304 s). Open: stormblock#206 (forge mode), stormcentral#112 (staging + stormipmi config),
  #76 step 2 (anonymous admin), the server8 install (master).
- **#82 (install-config.yaml): owner answered 09-29 — OpenShift-shaped install-config (ssh, registry), all nodes start sno, clusters are day two. Next: schema crate, stormbootx delivery, stormpump apply, stormcentral/sc author. (Old note follows.)** 09-27: Two designs disagree: #82's
  OpenShift-shaped file delivered at first boot (stormbootx, sealed config volume) vs stormpump
  docs/install.md (`install.storm.io/v1` InstallConfig, nodes by `match`, pushed to running nodes,
  recert). CLUSTER.md says "no install-config" (stale). Recommendation on the issue: #82's shape
  + `options` + `match`, one crate in stormcos, first-boot delivery now, push/recert later.
- **#147 (P0, master 09-27 late): vmimages had no engine token.** Fixed dc1a7a4/7342775 (mount
  `sbrun` + `STORMBLOCK_TOKEN_FILE`); no other engine caller lacked it. Stage test passed at 7342775
  (2872 s) together with #81's kubelet serving cert.
  **09-28:** fix still in source (build-goldens.sh:2673). 11.51 lacks both halves; the goldens that
  carry them are in release requests #136 (stormpump-10e9e574601b) and #124 (vmimages-f5e8c1f726e5),
  (#81's rustkube-node #164 needs rustkube-apiserver #161 with it). Nothing left here; closes when the master's VM gate passes on a release. Goldens staging: `stormcentral component stage
  stormpump rustkube-apiserver rustkube-node` (tmp/stage-golden.log). Done-when (VM gate on
  C2NR0Q2 in a release) is the master's.
  **Stuck 09-27 ~21:30:** stage build fc7af3c8c69b queued behind a golden builder whose seals fail
  (`no NVMe device appeared`, ~1 h each): stormcentral#108 (P0). Close #147 when the golden is recorded.
- **#144:** server1 will not come up soon (BIOS has the UEFI network stack off: owner). Do not wait
  on it. The live check on C2NR0Q2 waits on the owner's go-ahead.
- **#144, build farm (P0, owner 09-27).** The master brings server1 up through its BMC
  (stormbootx ISO via minismbd, `boothost/<serial>` → 11.50). stormcos's side is what a
  build-farm node needs once it boots: the buildbox2 VM from the golden, with /work on the
  blade's local drives. Plan: `deploy/build-farm/buildvm.sh <node>` (idempotent; namespace
  `build-farm`, a `work` claim of the stormblock class, cloud-init with the build key, VM
  `buildbox2` sized from the node's allocatable minus a reserve, a fixed MAC per node for a
  DHCP reservation), `DRY_RUN=1` prints the objects; `docs/build-farm.md` says what exists and
  what each remaining step waits on (buildbox2#2 seal, golden distribution #129, VM address
  stormvm#40, blades' extra drives). buildbox2's own session makes the golden.
  **Done 09-27 (ac5b685):** script + doc + `deploy/test/build-farm.sh` (sc-build passed at f7d92c8). Not yet run on a
  blade. Next: run buildvm.sh on server1 when the master has it up and a buildbox2 golden exists.
  **09-27 later:** server1–8 BMCs are on g11 (.10–.17), but no blade runs stormcos yet (only
  C2NR0Q2 answers :6443; stormcentral registers only C2NR0Q2). A live run on C2NR0Q2
  (`GOLDEN=fedora-44-x86_64 CORES=2 MEMORY_MI=4096 WORK_SIZE=8Gi`) was refused by the session's
  permission check (shared-cluster change); it waits on the owner's go-ahead.
- **#64 parked (P2).** The ironprom work stays and ships with the next release.
- **#135 (P0) diagnosed 09-27 ~18:00, waiting on stormpump#54 (P0, proposed).** Not the #104
  mount: the node never rebooted since 14:02; registry and stormstorage left stormpump's
  running set at 14:14–14:17 and were never restarted (beacon 17→15 running, 0 failed;
  PID 1 EMFILE at 14:39). Read through the console's logs plugin:
  `curl 'http://192.168.30.2:9094/api/plugins/logs/events?app=<app>&last=N'`. Left: the
  install check "sbregistry answers on :5100"; close when stormpump#54 lands in a release.
  **09-28:** stormpump#54 closed; its fix is golden-stormpump-10e9e574601b (release request #136).
  Install check filed as stormcentral#136 (P1, `curl -sf http://$NODE:5100/readyz`). Nothing left
  here; closes when a release with #136's stormpump is published.

### 0. 2026-09-26 — P0s from the master: #104, then #105

The master composes, installs and power-cycles; this session builds goldens
and reports. #58 closed 09-26 (the stage path works); #60 stays open for the
Dell.

- **#104, the engine token for every consumer (stormcos half done: fce3ddb, golden-stormpump-9c89f4268f38, release request #113; open for the consumers: rustkube-node#66, stormblock-registry#48 and stormcentral#43 at P0, stormdrive#14 and stormvm#44 at P1).** 11.44's
  stormblock (v19, `auth: required`) mints `<data_dir>/api_token`, and its
  data dir on a node is `/run/stormblock/engine` (host tmpfs, mirrored to
  `stormblock-state`). Plan: every consumer's stormpump unit mounts the host's
  `/run/stormblock` read-only (the parent always exists, because the initramfs writes
  handover.json there; `engine/` appears in the bind once the engine starts), so
  the token is at `/run/stormblock/engine/api_token` everywhere, with
  `STORMBLOCK_TOKEN_FILE` set to it. The registry is told with
  `SBREGISTRY_STORMBLOCK_TOKEN_PATH`. The kubelet and stormvm already have the
  host's /run. The rest is in other repos: stormstorage's `token_file` and
  stormconsole's `[stormblock] token_file` live in stormcentral's
  components/stormcos.toml; the kubelet sends no engine token
  (rustkube-node#66); stormdrive and stormvm call the engine without a token.
- **#94 (09-27, closed), the console's engine token.** The #104 mount was not enough: stormconsole
  reads only `[stormblock] token_file`, stormstorage only `[local] token_file`.
  Both set in `build-goldens.sh`, checked by `deploy/test/service-configs.sh`.
  stormcentral's components/stormcos.toml has the console right, but puts
  stormstorage's `token_file` at the top level, where it is ignored (stormcentral#72, P1).
- **#60 (09-27), ssh login gets sc: blocked on stormcentral#73 (P1).** Everything is
  in 11.50, which runs on the Dell. The Dell's checks never ssh in, and sessions may
  not `ssh root@`. Close #60 on #73's `ssh root@node sc get nodes` result.
- **#62 (09-27), one component one golden: blocked on stormcentral#86 (P1) and two owner
  decisions** (a `<component>-bin` member name for binaries goldens; fedora's CLIs from the
  daemons' own goldens vs new per-CLI goldens). Compose reads image.toml at f2af020 for ever
  and silently drops picks with no member (11.44's sc/stormcert/rustkube/stormrdp never
  shipped). Landing #62 before #86 would stage goldens that expect `/opt` mounts no release
  has. Plan on #62.
- **#64 (09-27), metrics at every level: owner chose collection on the node.** ironprom on
  the host network (:9091) with `deploy/metrics/ironprom-node.yml`, loopback targets, tokens
  that stay on the node. Tested by `deploy/test/ironprom-node.sh`. Shipping it needs
  ironprom registered in stormcentral (a session and a service golden) and stormcentral#86
  (image members). Component gaps are in docs/METRICS.md (stormdrive#18, stormvm#48,
  cadvisor#3 at P1). Close when check-metrics.sh exits 0 and stormcentral#87 runs it.
- **#76 (09-27), control plane off anonymous. Step 1 in progress:** the apiserver golden mints
  client certs (stormcert `client`) for kube-controller-manager, kube-scheduler and the kubelet
  (`system:node:${NODE_NAME}`, `system:nodes`); the apiserver takes `--client-ca-file`; the
  consumers present them. Anonymous admin stays on `sno` until every anonymous caller has an
  identity (console: stormconsole#33; vmimages, stormipmi; stormcentral's checks).
- **#77 (09-27), storage profile start lines:** `check-boot-starts.py` (run by stage-build.sh)
  checks every start line against the profile's image spec. Which the storage profile is
  (own control plane, as image-storage.toml's header says, vs storage only) is the owner's call.
- **Session restart 2026-09-27 ~12:40: where things stand.**
  - #76 step 1 pushed (81f5a10): certificate mints plus consumer flags. Not verified: its stage
    run (`ONLY="rustkube-apiserver rustkube-controller-manager rustkube-scheduler rustkube-node"
    deploy/test/stage-build.sh`) timed out waiting for a dev slot. Re-run it; close step 1 on a
    pass. Step 2 (anonymous admin off) waits on identities for stormconsole#33, vmimages,
    stormipmi, stormlb and stormcentral's checks, and on the owner's choice of RBAC role for them.
  - #77: check-boot-starts.py pushed (1c79493). Not run yet: `ONLY=stormpump PROFILE=sno` and
    `PROFILE=storage deploy/test/stage-build.sh`. Needs the owner's decision: storage profile
    with its own control plane (image-storage.toml's header; recommended) vs storage only.
- **#81 (09-27), security: started.** Plan:
  1. `docs/SECURITY.md`: an inventory of every listener on the Dell (port, TLS, auth, who calls it),
     probed from stormcentral.
  2. `deploy/test/check-security.sh`: fails on any plaintext or anonymous listener, excluding
     health-only ports.
  3. A per-component issue for each gap. Known: #76, stormblock#107, stormstorage#6, stormcert#14,
     cadvisor#4 and #143.
  Then the standing `short` test via the stormcos test container (docs/test-standard.md).
  **09-27 evening, in progress:** check-security.sh run on 11.51: 36 open, 35 break the rule
  (new: 4222 unidentified, 4245 hubble-relay; 5100/9093/9193 back). Doing now, in order:
  (a) commit the check as verified + refresh the inventory for 11.51; (b) kubelet :10250 serving
  cert from the node CA (apiserver golden mints `kubelet-serving`, kubelet waits for it and takes
  `--tls-cert-file`); (c) file the component issues that do not exist (stormd, stormdrive,
  stormconsole TLS + its fastetcd plugin as a TLS client, vmcloud-image-operator, registry,
  stormlb ingress TLS, stormcos-cilium metrics/Hubble TLS); (d) fastetcd mTLS (fastetcd and the
  apiserver both support it) waits on the console's fastetcd plugin speaking TLS, or the console's
  etcd page breaks; (e) the standing short test: whether it gates publish while known gaps are
  open is the owner's call.
  **Done 09-27:** (a) ace2c0f; (b) 3c376d6, stage run `ONLY="rustkube-apiserver rustkube-node"`
  queued on dev (tmp/stage81.log); no wait possible (stormd#31: applets always exit 0), first-boot
  race is rustkube-node#89; (c) all filed and prioritised (stormd#32 and stormconsole#47 P1, rest P2),
  SECURITY.md names each; (d) is #146 (P1, proposed after stormconsole#47). **Asked the owner (e):**
  gate on every listener (blocks every publish until all gaps close) or ratchet (known gaps listed
  with their issue report skip; a new or regressed listener fails).
- **#105, fastetcd power-cut corruption.** Root cause stormblock#171 (P0),
  recovery fastetcd#37 (raised to P0 on 09-26). *(Since: fastetcd#37 and #105 closed; the backup volume shipped as
  #132, golden-fastetcd-backup-3ebbbf5a8159.)* When it
  lands, one commit: a `fastetcd-backup` blank golden (data1, image.toml
  pallet + volume + `rd.stormblock.mount`), mounted in `30-kube`'s fastetcd
  unit, with #37's `--backup-dir` in fastetcd's config. Not before #37: a
  mount of a volume the release lacks stops fastetcd starting. Plan is on #105.

### 0a. 2026-09-24 — core first: fallback and PVC

- **Verified on 11.43 (built and installed by stormcentral):** a claim binds,
  its pod runs, deleting the claim reclaims it (volume and PV gone), and a
  system-wide `sync` returns afterwards. On 11.39/11.40 the reclaim never
  completed and `sync` wedged the node. Root cause: stormblock's ublk teardown
  stopped its queue workers before STOP_DEV, so the kernel's writeback during
  teardown was never answered (fixed in aa4e8cc); with stormpump 88209c7 and
  rustkube-node b60b189.
- **Releases and installs go through stormcentral**, not root scripts
  (see memory builds-through-stormcentral); 11.43 images carry only
  stormcentral's ssh key, so tests go through the API (:6443, :9090).

- **Boot chain, as captured on SOL:** stormbootx (USB) claims `boothost/<tag>`
  and attaches the image over NVMe/TCP; it then starts `BOOTX64.EFI` from the
  image, which is **stormuefi 0.6.0**. stormuefi lists the pallets, verifies
  them, selects from its boot ladder and starts the kernel. **The ladder is the
  A/B mechanism.** Today it has one candidate (`kernel1`, `tries=3 ok=0`, never
  marked ok), and the installed disk has no ESP or pallets, so falling back to
  local boots nothing (stormblock#123). Fallback = the flow-over lays ESP +
  stormuefi + pallets on the disk, the running node marks a boot ok, an
  upgrade writes a second candidate; stormbootx only falls through (#3, #11).
- **Second drive:** BIOS failover, owner's call; not a project.
- **Found and fixed 09-24:** the PVC reclaim left a claim's filesystem mounted
  by the engine, detached the recoverable ublk device under it, and every
  `sync` hung for ever (D state, `submit_bio_wait`); the 11.37 reinstall hung
  on it. Fix in three parts: stormblock refuses a detach under a mount
  (0718bd1), stormpump unmounts on the last release (23aaab7), the kubelet
  releases a container's volumes on removal (c3d7d0b). 11.38 carries them;
  the PVC test now ends with a node-wide `sync` check.
- **Staged builds (#58, P0):** `STAGE_DIR` + `ONLY` in `build-goldens.sh`
  build named goldens as `stormbuild` from fetched trees into tars for
  stormcentral to seal (docs/goldens.md, "Staged builds"). Test:
  `sc-build deploy/test/stage-build.sh`. All five (`stormpump fedora
  rustkube-*`) staged and checked as stormbuild on 09-24 (1731 s, no lockfile
  workaround; rootless podman works since stormcentral#12's relabel).
  stormcentral's builder staged them (build c233d70f4810, stormcos 4354529)
  and 11.43 carries them; 11.43 installed on the Dell and passed stormcentral's
  checks on 09-24. The apiserver's 48M was too small (#75, now 80M). Left for
  done-when, i.e. #60 working: the node-admin one-shot ran before
  stormcert-sa finished (stormd#16, P1). After a cold power-on on 09-25 the
  Dell brought up only stormblock (#85). stormcentral has no ssh +
  `sc get nodes` check yet.
- **ssh login gets `sc` configured (#60):** the stormcos half is in (read-only
  `stormcert-data` in the fedora container, `/etc/profile.d/sc.sh` writes
  `~/.sc/config.toml` on first login; the apiserver golden mints the token
  with stormcert's `node-admin-token` one-shot). stormcert#5, rustkube#79 and
  sc#3 are closed. Left: a release built from those sources and a fresh
  install; close #60 only when `ssh` + `sc get nodes` works there with no
  insecure flag.
- Never pipe a long-running check through `grep` inside a loop: the output
  was lost when the loop never ended. `cycle.sh` in the session scratchpad
  writes each line as it happens.

### 0. In flight — 2026-09-23 (owner's asks, in this order)

- [x] **Disk layout** (stormblock v16.1.0, release 11.34): system 116 GiB at the
      front, data 1.7 TB last with 4x in-place growth room. Reinstalled on the
      R230; a hard power cut kept a ConfigMap; boots local. Local cold-boot
      (ESP/kernel on disk) is stormblock#123; A/B is the running-upgrade path.
- [x] **PVCs** (verified 11.36): a claim binds and mounts (one PV, WFFC, node
      affinity, data role, 1M–1T ladder); `dataSource`/`dataSourceRef` clones
      another claim (across namespaces) or a golden; the node's data containers
      are bound claims in `kube-system`; delete reclaims. 11.37 adds a flush
      before cloning. Still open: external StorageClasses through the CSI node
      client (kubelet `csi.rs` exists, not wired); VM disks from claims
      (stormvm#27).
- [ ] **VM disks**: adding a drive does not work, is not hotplug, and the VM never
      comes back after the "reboot required".
- [ ] **VM snapshots**, in preparation for live migration.
- [ ] **NetApp shelf (owner turning it on soon)**: low-level format the drives
      (NetApp ships 520/528-byte sectors; `sg_format --format --size=512`,
      hours per drive, run in parallel), enrol them as data, make one drive the
      alternative boot device, and test RAID-1 of volumes across drives.
      Before power-on: confirm the image carries sg3_utils and the SAS HBA
      driver, and that stormdrive shows the drives.

### 1. Changing release on an installed node (stormblock#122, stormbootx#11)

Once a node has flowed over, the probe boots its disk whenever the volume names
match, while stormbootx still loads the *new* release's kernel and initramfs
from its claim. So a release change is currently half-applied, and the update
path does not adopt the kept data half. *(Since: the boot intent is built, stormblock#148 / v20; what is left is
stormbootx#11 and stormblock#122.)* Build the boot intent (install / local /
auto, stormbootx#11) and the data-half adoption (stormblock#122) before
repointing boothost to a different release. Test the way #118 was tested: a
marker, a release change, a power cycle, and the marker still there.

### 2. Upgrades have never been tested

No release has ever been installed over a running node as an upgrade — every
release so far has been a fresh install after a power cycle. Untested:
whether a golden clone swap preserves the data slab, whether the previous
pallet remains bootable, and whether the ladder falls back when the new one
fails verification.

### 3. Still open

- stormrfb is selectable but noVNC remains the default, per stormrfb's own
  gate: a Linux guest and a Windows installer driven through the stormconsole
  relay. The framebuffer works now, so the gate can finally be attempted.
- The console cache kept showing a VM the apiserver had already deleted, and
  Delete then 404'd on it. Root cause not established.
- IP per machine now falls back to the node's neighbour table; unverified on a
  guest that actually takes a lease.
- SPICE, and a native RFB endpoint for thin clients, are unbuilt (browser
  clients work today). Note that installing the display modules pulled in
  `qemu-ui-spice-core`, so the qemu side of SPICE is now present in the golden
  even though nothing offers it.
- `virtio-gpu-pci` works from 11.29 onward. It had been unavailable for weeks
  because `qemu-device-display-virtio-gpu-pci` was never installed on the
  build host — each Fedora display is its own package, and a missing module is
  silently not copied. Worked around by rendering `virtio-vga` (a better
  console adapter, so that stays the virtio default) which left the original
  gap in place. The build now refuses to seal a qemu golden missing a module
  for any display stormvm can render.


- 2026-11-24 #490: came back without a hardware result. forge1 runs 12.97 as the new forge (installed 11-22), but its kept syslog stops at that boot and no machine claims from it yet. Re-parked with wait-hardware on forge1; the owner's tests (self-enrol, second node, re-install, blacklist) are the master's.
- 2026-11-24 #490: the wait-hardware was released again by stormcentral's stale-wait sweep (#1703), since forge1 passing 12.97 meets it. Re-parked with wait-owner --until the master runs the enrolment tests (a pvetest claims from forge1 and enrols).
- 2026-11-24 #626: released by #1703's sweep with no change; re-parked until the master re-proposes stormcos-cilium#38 at P0 (note sent).
- 2026-11-24 #215: closed. The install check's LoadBalancer step answered off the node on pvetest1 12.97 and server8 12.94 (address in 0.5 s, reachable in 2.0 s).
- 2026-11-24 #256: the master's registry edit (stormconsole install_token_file) is applied. Shipped; the proof is the console start line 'install_token_file read: the install token signs in as'.
- 2026-11-24 #82: apply verified live on forge-delivered installs; ISO chain verified per link. Parked until the master installs a test machine from storminstall media (wait-owner --until).
- 2026-11-24 #558: umbrella. stormcos's half is #877 (in release; the stormfw task has NODE_NAME, no --no-boot, restarted on exit). Moved after stormfw#1 and stormfw#14 (audit -> enforce).
- 2026-11-24 #374: the six caller edits applied by the master; builds in the next wave. Before required: stormpump#201, sectionsystems/ironprom/csi on https (sent to the master), stick/media >= v0.36.0, plain counter flat. Held after stormpump#201.
- 2026-11-24 #371: flip ready on wip/371-stormd-tls (VM pass sc-build-5c55e41c09); parked until the master names the [node_tls] console image. Also fixed CLUSTER.md user-words (29e8c02, #1561 closed).
- 2026-11-24 #374: stormpump#201 closed (539f800); boot_listen already set here. Held --after-install stormpump>=539f800@any:pve to measure the plain counter, then required.
- 2026-11-24 #320: shipped (proof: vmimages 'serving certificate loaded from /data/stormcert/vmimages.crt' on the console). allowAnonymous removal is vmcloud-image-operator#16.
- 2026-11-24 #241: master applied stormcluster [service_tokens] (+vmimages); its build follows the wave. Parked until a release carries it, then cluster-test + a cross-node placement (I run it).
- 2026-11-24 #1477: rtbench registered by the master; merge checked on sc-build-cf12702dff, main d9c8337; stages rtbench f8c387ee5d05 + stormpump 9aca4f6492d3. Held after stormpump#295 (per-machine isolation); asked the master to queue #295.
- 2026-11-24 #1477: stormpump#295 done; INSTALL-CONFIG realtime row (3167f18); stormpump stage fdd0248a1b89; storminstall#50 filed. Parked until the master sets realtime: on a 4+ core test machine and installs it.

## 2026-11-25 — #996 (P0): the release blocker
- Cause: [slab] size = rest = 48G disk − ESP − pallets (~26G) − [data_slab] 21G = 1022 MiB; the data slab's 16G→21G growth ate it (12.97: 6.4 GiB). cilium maps 719 × 1 MiB slots, its real content, not an oversized template. stormcentral's compose reads mapped bytes as 0, so it never grew the slab (filed stormcentral#1731).
- Fix: [slab] size = "10G" with the slot budget in image.toml; slab-fits.sh checks it is explicit and the disk ≤ 64 GiB (~57 GiB). Then sc-build, stage, tell the master to run the wave.
- VM PASS sc-build-e1c5e965c3 at 6fd76a3; stormpump stage ec2ea871b7d4; master asked to run the wave. Closes on 12.99 composing (system slab 10.0 GiB).
- 2026-11-25 #137: stormblock-registry#156 and stormcentral#542 closed; parked until the master's forge1 registry steps and a node on forge1, then one catalog read closes it.
- VM PASS sc-build-e6832121d2 at 0f8e49b (cadvisor-rbac, ironprom config 19 jobs, user-words, apiserver stage step 2 on). Parked on the master: apis token_file + probe, build cadvisor, name G.
- 2026-11-25 #668: 13.00 carries the prune; parked on the master's server1 switch test (one-time delete of the two pre-Reconcile flowsdn DaemonSets first).
- 2026-11-25 #355: VM PASS sc-build-8e79bee497 at 15f33ea (registry-auth test, TLS unit, minted pair, kubelet https). Held after stormblock-registry#253; the master's client configs ship in the same release.
- 2026-11-25 #1624: re-copied 82-stormblock-crds.yaml from stormblock bc116c4 (NodeInstall CRD + nodeinstalls rights; storm-block subject kept); stormblock-objects.sh publishes a NodeInstall as storm-block/stormblock. On fix/1624-nodeinstalls until the VM run passes.
- 2026-11-25 #1624: merged a8f4805, apiserver stage fa861196d616, shipped (proof: the node's NodeInstall on the apiserver).
- 2026-11-25 #355: wiring on wip/355-registry-tls (registry serving mint, TLS env + client CA, 05-registry-auth task + test, kubelet --registry https + --registry-ca, PID 1 probe https). Filed stormblock-registry#253: the registry must start without its pair. Merge after #253 + the master's client configs in the same release (vmimages endpoint, stormupdate, minismbd, stormcluster [registry] tls = true).
- 2026-11-25 #355: merged 2677544 (checked on the merge, sc-build-ce9679d690); stages 906da008dbea / 087f02d40b45 / 3ab7ae5c36ad; shipped (proof https :5100/healthz). The master makes the four client configs in the same release.
- 2026-11-25 #1626 (P0): cause confirmed: stormcert-agent sa-token writes "{token}\n" (main.rs:1554). kube 0.99 doesn't trim, and the header refuses \n. Filed stormcert#177 (write bare and rewrite newline-ended files). Stage check on wip/1626-token-newline (negative control against today's stormcert); merge with the apiserver stage carrying #177.
- 2026-11-25 #1626: positive on sc-build-713b6c0ecd (stormcert dfc576b, 26 tokens bare); main bc41021; apiserver stage 636b6171a254; shipped (proof: stormfw policy ready via apiserver).
- 2026-11-25 #828: nothing new on forge1 (last install 12.97 on 11-22); parked wait-hardware forge1 (warm resets, not an install); master warned about #1703's sweep.
- 2026-11-27 #828: #237's 'hardware boot ran' was fresh 14.09/14.11 installs, a checks-only pass and a 14.12 upgrade (running), not the warm resets. Still wait-hardware forge1: 3x `testhost power forge1 reboot` on an installed release (14.12 once its upgrade passes), reinstall the same release, 1 more reset; pass lines on the issue. Commented on #828.
- 2026-11-27 #828: closed by the master (forge1 on 14.12-flowsdn, fleet is flowsdn since 11-25; the cilium warm-reset module path is on no machine). Warm-reset proof dropped with it; a flowsdn warm reset losing modules would be a new issue with its own evidence. Code that shipped stays (boot-ok module check, stormpump#217, stormblock#552, stormuefi#70, 3baf346).
- 2026-11-25 #1490: owner = stormupdate (rolls releases). stormcos ships 99-machineconfig.yaml (CRDs + writer role); stormupdate#70 filed (pools per role, rendered config per release, never deletes). Test machineconfig.sh. On fix/1490-machineconfig until the VM run passes.
- 2026-11-25 #1627: system:auth-delegator bound to both registry SAs (95-registry.yaml); registry-images-rbac.sh checks TokenReview + SAR. Branch fix/1627-registry-auth-delegator.
- 2026-11-25 #1490: merged f9e1fca, apiserver stage 8768f2d3d5f0, held after stormupdate#70 (rustkube#395 filed). #1627: merged 57fc3e3, stage a5f3a696ffc6, shipped.
- 2026-11-25 #1491: front = stormlb#48 (Routes) + ironprom#86 (bearer query API), filed; kubelet volume stats rustkube-node#456 is shipped. Held after stormlb#48 and ironprom#86; stormcos then ships the Route + ironprom's auth-delegator binding.
- 2026-11-25 #1491: branch test found rustkube doesn't serve routes/status (404). Filed rustkube#397; held after it plus ironprom's image and argv.
- 2026-11-25 #1491: VM PASS sc-build-c8d8bf28ed (apiserver b5de73825375 with rustkube#397); pins on the branch (e398da5). Parked until the master's ironprom argv, then merge, stage, ship.
- 2026-11-25 #1490: stormupdate#70 built (golden-stormupdate-b128fae38c4b). Shipped (proof: the master pool's status.configuration names a rendered config). The full upgrade+prune check runs on the first testhost update.
- 2026-11-25 #143: flip prepared on wip/143-cadvisor-tls (CADVISOR_TLS default 1, ironprom job https + ironprom.token, check-metrics https, docs). Needs the master: cadvisor's [[component.apis]] token_file + stats probe /healthz/collecting (consistency pass 11-20), then name image G (TLS argv). Then SHIPS_WITH rustkube-apiserver cadvisor@>=G, merge, stage.
- 2026-11-25 #996: closed. 13.00 composed (system slab 10.0 GiB, disk 58 GiB). Also: stormcos#355 <-> stormcluster#127 deadlock sent to the master.

### 2026-11-27 — #1026 (P1): anonymous reads Secrets on sno — paused for P0 #828

- Found, no code yet: the hole is rustkube's `--dev-anonymous-admin` (sno only, build-goldens.sh `APISERVER_EXTRA`). rustkube's RbacEngine (`pkg/apiserver/src/rbac_engine.rs`, `authorize_with_reason`/`is_superuser`/`rules_for`/`who_can`) allows `system:anonymous` everything before any binding is read. RBAC has no deny rules, so a stormcos manifest cannot take Secrets away from it. The fix is a rustkube change: the grant stops covering core `secrets` (file + propose on rustkube).
- Blocker on our side: stormipmi runs on every SNO with no identity (#380 open). It reads and creates Secrets (BMC credentials discovery.rs:381, machines.rs:995, override token overrides.rs:427). Its kube config already takes `token_file` (main.rs). The carve-out must not ship before stormipmi uses its own token. stormcos part of #380: SA in storm-ipmi, ClusterRole (baremetalhosts + status, bmcdiscoveries/status, machineboots, nodethermals + status, nodes get/patch, leases, secrets get/create, its CRDs), a `stormcert-sa-stormipmi` mint and an RBAC test like stormlb-rbac.sh. Then a stormipmi issue for the registry `token_file`. stormlb (#395) and the stormcentral checks already have identities.
- Test, when built: real rustkube with `--anonymous-auth true --dev-anonymous-admin true`. Anonymous get/list/watch/create on Secrets → 403 (kube-system and others). `kube-public/cluster-info` → 200 (#1553 constraint). Nodes still 200.
- Residual to state on the issue: anon-admin minus Secrets can still mint a TokenRequest for kube-system/node-admin or impersonate. Only #76 (flag off) closes that; the issue accepted "whatever else stays open for now".

### 2026-11-27 — #380: stormipmi's identity (blocks #1026)

- Doing: 86-stormipmi.yaml (storm-ipmi/stormipmi; ClusterRole from stormipmi's source b38e753: BMH/BMCDiscovery/MachineBoot/NodeThermal get/list/watch/create/update/patch + status, CRDs create + get/patch by name, nodes get/patch, events.k8s.io create/patch; Role kube-system Lease; Role Secrets get/create in `metal` only, Namespace metal), mint stormcert-sa-stormipmi, stormipmi-rbac.sh, stage check. Then: stormipmi issue for `[kube] tokenFile = /data/stormcert/stormipmi.token` in its registry config, then #1026.
- VM PASS sc-build-05f75393f5 (stormipmi-rbac + ONLY=rustkube-apiserver stage). Staged ee9e6d616bc7: golden-rustkube-apiserver-ee9e6d616bc7, golden-stormpump-ee9e6d616bc7 (the root carries manifests.d, #1665). Closed #380. Filed stormipmi#124 (registry tokenFile; my token can't prioritise it: asked of the master). #1026 now --after stormipmi#124. A host outside `metal` would get 403 on its Secret: add that namespace's Role if one turns up.

### 2026-11-27 — #1555 (P0): the bootstrap-tokens link (stormpump#340, forge1's enrolment)

- Master: do it now. The issue's "ship with #1026" was this session's own condition, and the master's order overrides it. It adds no exposure while anonymous admin stands (anonymous is cluster-admin: it could make its own token, or approve its own CSR, #901). Link `05-bootstrap-tokens.yaml -> /state/config/bootstrap-tokens.yaml` in lay_cluster_manifests (apiserver golden + stormpump root), stage checks for both, INSTALL-CONFIG.md rows. One build: ONLY="stormpump rustkube-apiserver" stage-build; then stage both.
- Build 1 sc-build-3fe7fabb80 FAIL: the #261 network-link check asserts every manifests.d link is under /pallets; exempted 05-bootstrap-tokens.yaml by name and target. Rebuild.
- VM PASS sc-build-505d86eac2 (ONLY="stormpump rustkube-apiserver": both links, #261 check, staged 2). Staged 91cf23e7f4b2: golden-rustkube-apiserver-91cf23e7f4b2, golden-stormpump-91cf23e7f4b2 (ec886ee). Closed #1555. Node proof is stormpump#340 (forge1 upgrade on a release with these: PID 1 should say signed for x84pyo), the master's.

### 2026-11-28 — #1697 (P1): secret scan, stormipmi-rbac.sh:115

- My #380 fixture: a literal 16-hex `token-secret`. False positive, fixed by generating it in the test (od /dev/urandom), not allowlisted. One build: the RBAC test + gitleaks on the file if the VM has it; the nightly scan closes the issue.
- VM PASS sc-build-4678b2ff6c (cd2391c). No gitleaks on build VMs; left open for the nightly scan to close (commented).

### 2026-11-29 — #1698 (P2): Rust control container — waiting on the owner

- Plan is docs/RUST-CONTROL.md (744a46d). Before any code, asked the owner on #1698: (1) the shell/script contract: a bash-compatible Rust shell + uutils (recommended), nushell, or programs only; (2) where the new tools live (sshd, smartctl, nvme, ipmitool, mstflint, tlshd have no mature Rust replacement): one component per family (recommended) or one stormcontrol. `wait-owner` set. On the answer: step 1, the per-command inventory with reference output from the current image.
- Withdrawn the same day: glennswest/stormshell-admin (created 11-29) already answers where the tools live, and proposes brush + uutils (the final shell/script contract stays the owner's, per RUST-CONTROL.md). stormshell-admin owns the executables and images (nonadmin base #2, admin image #1); stormcos owns mounts, integration and cutover. #1698 moved --after stormshell-admin#1.

### 2026-12-01 — #1699: unsupported research claim

- Remove the unverified Talos sequencing conclusion from `docs/research/2026-10-13.md`. Keep the dated research record otherwise intact; record the correction in CHANGELOG.md. After pushing the documentation change, run the single requested build and a focused documentation check.
- Done at `155472b`: the claim and now-empty section are gone. `sc-build-9107f02ef6` passed (11 unit tests and all-target check); a read of the pushed GitHub file confirmed the cited claim is absent and the action section remains. Close #1699 with this proof.

### 2026-12-01 — #1709 (P0): named forge1 client credentials

- Implement the forge1 image side of stormcentral#1996: bounded named-client signer policy, narrow read/map/seal RBAC, and explicit node-CA CRL wiring and refresh checks. Preserve stormcentral's existing enrollment and storage-admin identity.
- Coordinate the certificate subject and scope groups with stormcert#188 and the engine's per-request authorization and CRL enforcement with stormblock#772. Complete source and focused checks before one pushed `sc-build --wait` and one node test round. Close #1709 only after a named credential lists, maps and seals within its grant, denies another verb, and returns 401 after revocation on a forge1-class node.
- Source and checks pushed at `d9677b4`: named-client policy, three narrow SAR scope roles, node-CA CRL config, image/RBAC/CRL checks, and the forge contract in docs. Companion issue comments carry the exact CN/O and SAR contract. stormcentral reports stormcert#188 and stormblock#772 approved but paused by the owner; the batch build, image stage and node test await their implementations. Keep #1709 open and behind both dependencies.

### 2026-12-02 — #1710: named credential seal grant

- Add a ClusterRole with only `destroy` on `storage.storm.io` `volumes`, bound only to `stormcentral:scope:seal`, beside the existing issuer `storage-admin` binding. Leave `stormcentral:credential` without a dedicated grant. Extend the manifest, storage RBAC and live SubjectAccessReview checks; update the forge contract and changelog.
- Push the complete source before one `sc-build --wait` and one image boot/test round. Close #1710 only after an issued seal-scope credential can seal a forge1 volume and a map-only credential gets 403, or move it behind the exact external dependency if runtime proof is unavailable.
- Source and checks pushed at `5e4e72a`. The first build's seal role/binding checks passed, then the existing storage RBAC test rejected stormdrive's already shipped HostBusAdapter/CardOperation status rights (#1556). Correct the test's inventory and exact service-writer scopes in one fix commit; rebuild the same batch command.
- Fix pushed at `0a56af5`; `sc-build-026b98a844` passed the storage RBAC check, real apiserver certificate/SAR checks (seal allowed on volumes, map-only denied, slabs/images denied), and the rustkube-apiserver stage check. Requested the rustkube-apiserver and stormpump stages together as `0397c2781ad9`. Live forge1 proof and the image boot/test run remain pending on stormcert#189 issuing `sc-cred-*` certificates and stormcentral#1996 providing the credential command, then a release/install carrying these manifests. Keep #1710 open behind both issues.

### 2026-12-16 — #1736: stormcert:csr-signer's NodeCertificateAuthority RBAC

On 14.17 (C2NR0Q2, #1711 step 3), stormcert's publisher got 403 on GET of the CRD. So `nodecertificateauthorities.storm.io` was never registered and `oc get nodeca` was empty. stormcert's `nodeca.rs` does the following. It GETs the CRD, POSTs it if absent, and PUTs it to update the columns. It then GETs, POSTs and PUTs the node's object whole (no status subresource). Done:
`stormcos:csr-signer-nodeca` ClusterRole + binding in `84-csr-signer.yaml`. CRD `create` is in its own rule (it cannot be limited by name). `get`/`update`/`patch` cover that one CRD name. The objects get `get`/`create`/`update`/`patch`. The stage check is `forge-signer-check.py --nodeca`. The #286 check now selects its role by name.
Proof still to come: on the next pve install, `api:/apis/storm.io/v1alpha1/nodecertificateauthorities ~ "escrow"`. That needs a release, which is the master's.
Not done here: forge's own CRDs (`forge.rs` `ensure_crds`, `storm.io` machines etc.) use the same identity. They are registered only on a forge node and are not in this issue.

- VM PASS sc-build-251a4bbc90 (0e51ed8): nodeca-rbac.sh on a real rustkube. As stormcert:csr-signer, GET of the CRD returns 404, not 403. The run then did POST/GET/PUT on the CRD and POST/GET/PUT on the object, and the list carries escrow. Other CRDs, delete and list are refused. The stormpump and rustkube-apiserver stages passed, including the --nodeca check. Staged as 877c58bd9bd3: golden-stormpump-877c58bd9bd3 and golden-rustkube-apiserver-877c58bd9bd3 (release requests #1677, #1678). The issue stays open for the node proof (`oc get nodeca` carries escrow on a pve install of a release with these goldens), which is the master's.
- Node proof 2026-12-16: 14.18-flowsdn (pvetest1) and 14.18 (pvetest3) carry rustkube-apiserver and stormpump 877c58bd9bd3, and both installs passed. On each, GET /apis/storm.io/v1alpha1/nodecertificateauthorities returns 200 with one NodeCertificateAuthority named after the node. Its status.escrow.state is Usable, EscrowUsable is True (AllDirectoriesUsable) and generation is 5. observedAt was still advancing hours after the install, so the publisher is writing. Closed #1736.

### 2026-12-17 — #1737 (P0): 14.20 wave refused, busybox pin not imported on forge1

The refusal: busybox is pinned to sha256:a34ce92094b7…, but forge1 has no sealed `fstemplate-img-a34ce92094b7-root-raw`. The pin is not in stormcos's source. The cause is that forge1 lacks the old forge's inputs (pinned images and the stage builds' parent volume). That is stormcentral#2238, P0, filed by the master. No stormcos change is needed. #1737 is queued `--after stormcentral#2238`. When that closes: confirm that a 14.20 wave composes, then close #1737.
- 12-17 later: stormcentral#2238 closed with only the export 404 fixed (c8c1a1c), with no pinned-image import. `forge list` shows forge1 (also `forge`) still missing every `fstemplate-img-*-root-raw` from deploy/pinned-images.txt: busybox a34ce92094b7, the cilium images, hubble-relay and the CSI sidecars. 14.19 is missing 14 members. Filed stormcentral#2246 (import by digest on forge1) and re-queued #1737 `--after stormcentral#2246`.

### 2026-12-18 — #913 (P2): the CNI dhcp daemon on nodes (network-operator#32)

The `dhcp` plugin is in cni-bin (v1.9.1) and dials /run/cni/dhcp.sock. rustkube-node binds the host's /run at /run, and a pod's netns is /proc/<pid>/ns/net in the host PID namespace (stormpump_runtime.rs). So the daemon runs as a host task: boot.d 64-cni-dhcp, deploy/node/cni-dhcp.sh. It waits for cni-bin's dhcp, mkdirs /run/cni, removes a stale socket, then runs `exec dhcp daemon -socketpath`. Checks: the stage requires the unit as an untiered plain task and runs deploy/test/cni-dhcp.sh. That test uses the pinned dhcp: it waits once, serves (RPC 405 on the socket), and serves again after kill -9. Without the rm it fails with EADDRINUSE. It passed locally with the extracted pinned dhcp.
Build: one sc-build, ONLY=stormpump stage plus cni-dhcp.sh, then stage stormpump. Node proof: a lease in a pod on a dhcp VLAN is network-operator#32's live run, after a release carries this stormpump.

- Build 1 (sc-build-a085a27870) failed in stormpump itself: main e734c3a does not compile since c227195 (exec.rs:2896-2897 calls as_bytes() on &CStr). Filed stormpump#350; my P0 prioritize was refused (token). #913 is re-queued `--after stormpump#350`.
- Build 2 VM PASS sc-build-28a9932016 (44649d0, PIN=stormpump=9c27fd9, ONLY=stormpump): cni-dhcp.sh PASS on the image's busybox (waits once, serves, serves after kill -9); start tiers 18 early incl. cni-dhcp; `ok 64-cni-dhcp: start cni-dhcp`. Left: stage golden-stormpump once #350 lands (stage builds stormpump main), then a release; node proof = a dhcp lease in network-operator#32's live VLAN run.
- 12-29: on nodes with 14.30 (stormpump ffc6522345eb): pvetest1 and pvetest3 log `cni-dhcp: serving dhcp IPAM on /run/cni/dhcp.sock` on both boots of the install. New `cni-dhcp-lease.sh` (KVM guest, root): PASS ae19aac, sc-build-8cfbc0921d: ADD without the daemon fails on the socket; with it a lease on tagged VLAN 10 with network-operator's config, renewed, DEL, and a new pod after kill -9. Closed. The live `vlan` run through the kubelet is network-operator#32's.

### 2026-12-18 — #1739 (P2): build-VM ssh host key on nodes (forge1)

Cause: fedora-base is built once and reused. The newest one, golden-fedora-base-247cb4fee033, is from stormcos 2cfc6618a987 (11-16), before f00d76c (#1485, 11-20), and every fedora golden clones it, keys included. #1485's check ran only on the stage test's fedora, which builds a fresh fedora-base. Done: the fedora recipe rm's the base's keys; seal() refuses any golden with keys (exit); stage-build checks every staged golden; sshd-unit.sh removes /etc/ssh/ssh_host_* at every start (named by fingerprint; read-only → WARNING). Tests: sshd-hostkeys.sh (image keys, read-only) and seal-hostkeys.sh both PASS locally.
Round: one sc-build (sshd-hostkeys + seal-hostkeys + ONLY=stormpump stage, stormpump pinned 9c27fd9 because of stormpump#350). Then `component stage fedora` on the platform: it clones the old fedora-base and must log "host keys: removed from the clone" and seal. Node proof: on the next install, no /etc/ssh/ssh_host_* in the login container, and sshd still serves the node's own key. stormcentral#2288's forge2/forge1 rebuilds must come up with none.

- Build 1 (sc-build-57d96c7bf5, 190dfc1): sshd-hostkeys and seal-hostkeys PASS; the stage exited 2 at my new all-goldens check. With no key, `ls` exits 2, and pipefail plus set -e killed the clean case. Fixed with `|| true` and checked both cases under set -euo pipefail. Cancelled the automatic retry (c64adac294).
- Build 2 VM PASS sc-build-06c14d28d3 (93ac2bf, PIN stormpump 9c27fd9): sshd-hostkeys PASS (image keys removed and named; read-only warned); seal-hostkeys PASS (the build stops even under ||); the stage says "ssh host keys: none in any of the 1 staged golden(s)". Closed the auto-filed #1741.
- Test round blocked: `component stage fedora` → 400, "fedora needs input images and has none of: stormblock, stormdrive, sc". forge1 does not have them yet (the forge migration: stormcentral#2236/#2288). Queued #1739 `--after stormcentral#2288`. Then stage fedora: it must log "host keys: removed from the clone" and seal. Node proof: no /etc/ssh/ssh_host_* in the login container on the forge2/forge1 fresh installs.

### 2026-12-19 — #1740 (P1): the registry serving pair lacks --node-names (stormcert#218)

Done: `--node-names` on stormcert-serving-registry, -vmimages, -cadvisor and -router; the registry keeps registry.storm-registry.svc. The stage asserts all 8 off-node pairs, and checks the minted pair names the build VM's PTR when one exists. stormcert main (a5333d7) contains ded09cf, so the apiserver golden carries it.
Round: one sc-build `ONLY=rustkube-apiserver` (the stormd config + agent checks), then stage rustkube-apiserver. Proof (the master's install on forge1 or pve): `curl --cacert <CA> https://<fqdn>:5100/v2/` → 401, and the same for the PTR name.

- Build 1 (f137b12deb): GitHub fetch of sc timed out (exit 128). Auto-retry 20261219-015031: mint-guard.sh FAIL on stormcert main a5333d7. Since ded09cf, `serving --node-names` writes node-names.json into an empty tier-0 before the mint guard refuses. Filed stormcert#219; my P1 was refused (token).
- Build 2 VM PASS sc-build-4ef60d5e7b (059d740, PIN stormcert=f46bdb8): mint-guard PASS; --node-names on all 8 off-node pairs; staged. The PTR check is weak here, because the build VM's resolver returns its hostname, which is already named.
- Not staged: a platform stage builds stormcert main and would ship #219's bug. #1740 is queued `--after stormcert#219`. Then stage rustkube-apiserver from main (carrying ded09cf and #219's fix). Proof on the master's install: curl https://<fqdn>:5100/v2/ → 401, and the same for the PTR name.
- 12-19: stormcert#219 fixed (10a25fc). VM PASS sc-build-ab5acaafb5 (8e04aa5, stormcert main, after an automatic retry of a GitHub fetch timeout): 8 off-node pairs with --node-names; a minted pair names the address's real PTR `sc-buildvm-6(.g8.lo)`, which differs from the hostname, proving ded09cf works. Golden already staged: golden-rustkube-apiserver-e617ade6d23c (stormcos 8e04aa5, requested by stormcert's session). Left: a release carrying it (releases are blocked by #1737 → stormcentral#2246), then the master's install and `curl https://<fqdn>:5100/v2/` → 401 for both names. #1740 is queued `--after stormcos#1737`.
- 12-29: 14.30 carries it (rustkube-apiserver ffc6522345eb: stormcos 2fa3522d, stormcert 85641557, both past the fixes). On pvetest1 and pvetest3 (14.30) the agent resolved `--node-names` to `pvetestN,pvetestN.g16.lo [ip]` and found registry.crt still current, which it says only when the pair has exactly those names. forge1 still runs 14.17 with the old pair: its 14.30 install stopped at the restart into the installer. `scripts/check-registry-names.sh <CA> forge1-p2.g16.lo forge1.g16.lo` is the issue's check; it fails on both names there today. Shipped; the proof reads forge1's stormcert log for both names. The CA is in kube-public/cluster-info.

### 2026-12-19 — #1766 (P2): mark disposable derived volumes (stormblock#241)
- stormblock 4cca453 has `rd.stormblock.derived=NAME,...`: before any export it checks each marked clone against its sealed golden and reseeds one that differs; the count is `derived_reseeds` in health. stormcentral composes from deploy/image.toml at the newest stormcos commit, and its `cmdline_for` only rewrites `rd.stormblock.mount=`, so the word in the spec's cmdline reaches every release. No new spec key, which stormblock's and stormcentral's parsers might reject.
- image.toml cmdline: `rd.stormblock.derived=cni-bin` (+30 bytes), with the policy comment. check-image-spec.py rule 7 refuses a data-slab, blank, state, -data or logs volume, a name no golden makes, an editioned volume (stormblock refuses to boot a marked name it cannot find), and a repeated name or word. New deploy/test/derived-volumes.sh. Passes locally, with cmdline-fits.sh.
- A node on its own disk reseeds cni-bin once per reboot after a network agent has copied its plugin in. That is expected and documented.
- Build 961a526 (job 9f070b1545) never started: "template 3899 has no complete buildbox2 provenance" (stormcentral#2230). Detached retry 20261219-054753-961a5262 posts on this issue. Queued `--after stormcentral#2230`. Then the same one round: derived-volumes.sh, cmdline-fits.sh, check-image-spec.py. Node proof: a release carrying this cmdline and a stormblock initramfs with #241, the master's install, and `derived_reseeds` in /api/v1/health.

### 2026-12-19 — #1764: stormcert signer for storm.io/sqlair-serving (sqlair-operator#2)
- The narrow Policy cannot be written with stormcert 0d25db2. PolicyMatch has only requesterGroups, usages and subjectPattern; a ServiceAccount's narrowest group is `system:serviceaccounts:kube-system`, so every kube-system ServiceAccount allowed to file CSRs would be approved. `dnsSuffixes = [svc, svc.cluster.local]` admits `kubernetes.default.svc`, the apiserver's name, from the root CA every pod trusts. Unknown policy keys stop the server, so nothing can ship ahead of stormcert.
- Filed stormcert#220 (match one requester username, admit only `<name>.<ns>.svc[.cluster.local]`, never the apiserver's names). My P2 was refused (token). #1764 is queued `--after stormcert#220`. Then: the signer mapping `"storm.io/sqlair-serving" = "root"`, the [[policy]], and a test on a real rustkube in the stage, like nodeca-rbac.sh.
- 12-19: stormcert#220 closed (1ee0126, 5d28a4f: `matches.requesterUsernames`, `allow.dnsPattern`/`dnsExclude`, checked for the CN too). Wrote: the signer mapping and Policy `sqlair-operator-serving` in the apiserver golden's stormcert-server.toml; `storm.io/sqlair-serving` in 84-csr-signer.yaml's signers. rustkube's CSR controller acts only on its `kubernetes.io/*` SIGNERS, so no controller-manager flag. The operator's usages (`digital signature`, `key encipherment`, `server auth`) map to serverAuth alone in stormcert. New deploy/test/sqlair-signer.sh (real rustkube, real SA tokens) wired into the apiserver stage; named-client-policies.sh skips the SQLair policy. SECURITY.md, CLUSTER.md, CHANGELOG. Next: one VM round, `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd ONLY=rustkube-apiserver`.
- VM PASS sc-build-d4d5fc0fa0 (3aa7587, stormcert 4dc4fa3, SC_TOOLS kube-apiserver,fastetcd). The first run (249e23a) failed on the stage's exact policy list, fixed in 3aa7587. Seeded: sqlair-operator-serving. On a real rustkube with real ServiceAccount tokens, sqlair-signer.sh: the operator's CSR is signed (db.ns1.svc, db.ns1.svc.cluster.local, chained to the node CA, 720 h). Denied: another kube-system ServiceAccount, kubernetes.default.svc, its cluster.local form, a.b.ns1.svc, db.ns1.example, clientAuth. Staged golden-rustkube-apiserver-c239ba237f38 (release request #1678). Left: a release carrying it on a test machine (blocked by #1737), then a SqlAirInstance becomes Ready. #1764 is queued `--after stormcos#1737`.
- 12-20: stormpump#350 closed. VM PASS sc-build-a268845efd (stormcos 7cee4bb, stormpump main 9460244, unpinned): cni-dhcp.sh PASS (waits once, serves, serves after kill -9), the stormpump stage `ok 64-cni-dhcp`. Golden: golden-stormpump-03f9edcfcc6c, already built from stormcos 3aa7587, which contains 44649d0; my stage found it unchanged. Left: a release carrying it, then network-operator#32's live dhcp VLAN run gets a lease. Queued `--after stormcos#1737`.
- 12-30: closed. On nodes: pvetest1 (14.30-flowsdn) and pvetest3 (14.30) seeded sqlair-operator-serving and list storm.io/sqlair-serving as a signer, on both boots. PASS sc-build-e5518fbd1e at 9de3335 (stormcert 537490f, rustkube 2b4c84b): sqlair-signer.sh with the config as moved by #1665. A live SqlAirInstance is sqlair-operator#2's (waits on sqlair#138).

### 2026-12-20 — #1826 (P0): seed the ktest-fleet delegated issuer (stormcert#223, ktest#48)
- Waiting on the owner: which DNS suffixes. The issue and stormcert's README say `.g16.lo`, but ktest's coordinator is ktest1.g8.lo and its enrollment tests use node1.g8.lo. Bare `.g8.lo` would let the issuer mint forge1-CA serving certificates for every main-LAN host. Recommended: `.g16.lo` only, or a dedicated subdomain. stormcert main has 2329aaf. delegate.issue is accepted only on `ktest-fleet` with the exact group and username, DNS suffixes and 8 to 30 days.
- Then, in one batch: ktest-fleet plus the admin bootstrap Policy in stormcert-server.toml, the stage's exact-list check, and a delegation test (issue, renew and revoke; refusals). Minting and delivering the issuer credential on forge1 is the master's.

### 2026-12-20 — #1723 (P0): RBAC for stormblock's revoked-client list (stormblock#773)
- forge1's engine health: `HTTP 403 ... not allowed to get configmaps in the namespace "storm-block"`, so every named client is refused with 401. 88-storage-identities.yaml now has Role and RoleBinding `stormcos:stormblock-revoked-clients` (get on the one ConfigMap; both stormblock ServiceAccounts), as stormblock b648b2bb. 99-stormcentral-forge.yaml has `stormcentral:forge-revoked-clients` (get/update/patch on it, create on configmaps in storm-block) for Group stormcentral:forge. Stage checks pin both exactly. New revoked-clients-rbac.sh runs them on a real rustkube.
- VM PASS sc-build-b36f7ab53e (4eac8d8). Build 1 failed: the test did not make 88's other namespaces (auto-filed #1829, closed by the pass). revoked-clients-rbac.sh: the engine's absent-list GET is 404 for both ServiceAccounts; stormcentral creates, gets, updates and patches the list; the engine reads it; every wider verb is 403. The apiserver stage passed with the exact-scope check. Staged golden-rustkube-apiserver-ac1b70388e16 (stormcert 8564155; release request #1791). Left: a release on forge1 (#1737), then forge1's engine health shows no `revoked_clients.error`, and a named client is no longer 401. Queued `--after stormcos#1737`.

### 2026-12-20 — batch #1828, #1827 (P0): 14.21 wave refused, stormipmi-data and fedora "backwards"
- 14.19 has stormipmi-data 8250493b5330 (stormcos f77591d) and fedora f899d86f89d6 (4589bd1). The wave fell back to older images (stormipmi-data e753c8377f76 from 9150c1c), because what the old forge sealed is `elsewhere` on forge1 (stormcentral#2327).
- stormipmi-data: the 14.20 wave's stage had failed and the key was held for a day. A forced stage passed (6dde54de78b5) and found the same content as 8250493b5330. fedora: e3be2fc4e6d2 (4eac8d8) was staged after the refusal, so it goes forward.
- `release compose` is refused for this token (403). The master's command: `release compose --from-scratch --pick stormipmi-data=golden-stormipmi-data-8250493b5330 --pick fedora=golden-fedora-e3be2fc4e6d2`. Both issues are queued `--after stormcentral#2327`. No code change, so no CHANGELOG entry.

### 2026-12-21 — #1832 (image.openshift.io still 503 on 14.19)
- Cause is in rustkube: `aggregation.rs` `check()` probes `/apis/image.openshift.io/v1` with the front-proxy cert but no `X-Remote-User` (upstream sends `system:kube-aggregator`/`system:masters`). The registry 401s a front proxy that names no user, so the APIService never becomes Available. stormcos's wiring (front-proxy pair, requestheader env, SBREGISTRY_APISERVER) is correct.
- Filed rustkube#408. P1 was refused for this token (403), so that is the master's. #1832 is queued `--after rustkube#408`. No stormcos code change. Closes on a release whose apiserver answers 200 with `imagestreams`.

### 2026-12-29 — #1687 (P1): snapshot-controller CrashLoopBackOff on pvetest3

- Read from the kept pods.log of pvetest3-1795752753 (14.09): not a start race (CRDs listed, caches filled at 04:15:36). Two faults in a row:
  1. Both replicas lead as `pvetest3` (rustkube-node#320); one lost the lease at 04:18:18 and exited.
  2. Every recreate failed: stormblock 409, "279 extent(s) map slots its slab records as another volume's" (stormblock#760). 14.13 the same (#1706). Fixed in 428cae44, in the engine of 14.16 and later; no such line in the kept logs of 14.14 to 14.30.
- Fault 1 is still live: the Dell's two replicas exited 10 and 8 times on 14.16 and 14.17, both passed. Its lease writes are slow as well (one timed out).
- Done 0ad8531: `replicas: 1` and lease 137/107/26 s in 93-snapshot-controller.yaml; leader-replicas.py; staged golden-stormpump-d19fba3e88be. Shipped; proof on the Dell: restartCount 0. Back to two replicas after rustkube-node#320.
- Filed: rustkube-node#497 (create error lost from the status), stormcentral#2603 (check prints only the reason).

### 2026-12-29 — #187 (P0): the new forge (held; nothing to build in stormcos)

- Done elsewhere: forge1 is the only engine forge; the old VM was archived and deleted 12-22; DNS names moved. 14.30 was composed on forge1.
- Not met: "updates keep data". forge1's 14.18 and 14.19 installs failed "data half kept", and 63 registry blob volumes are gone (stormblock-registry#314, stormblock#880; the install as cause is inferred).
- Order for forge1's next install: the release must carry stormblock#880's fix and registry >= b3be212 (0.102.0). 14.30 has neither (registry 5b9963a). The 12-29 upgrade to 14.30 failed (stormcentral#2550, #2551), and its record says boothost/forge1 stays at 14.30-flowsdn with the intent unchanged. Asked the master on #187 to disarm it. stormblock#880 has no priority and my token is refused there (403).
- #2550/#2551 cover the upgrade path; #1842 (P0) the full log volume on forge1.
- Closes when: forge1 takes N -> N+1 with "data half kept" passing, and every sealed image and registry blob from before still served. FORGE.md and BOOT.md refreshed.

### 2026-12-29 — #802 (P0): admin login (waits on the master; nothing to build in stormcos)

- Live: sign-in + TLS on nodes since 14.06 (stormconsole#372's proof on pvetest1; forge1's :9094 answers 401 over https on 12-29).
- Missing: the `admin` password on test installs, stormcentral#1222. stormcentral 271edeb4 mints only its viewer, plus stormcentral-check for paired cluster tests (#1809, the same code path to reuse).
- Deadlock still there since 11-26: stormcentral#1222 is held --after stormcos#802. My token is refused there (403). To-do card for the master: clear that wait; set stormdrive admin_gate = "enforce" (its condition is met).
- Then: one passed install that prints the password; sign in as admin, format a drive, make a storage-admin user; close.

### 2026-12-29 — #1826 (P0): ktest's fleet issuer, code

- Owner approved `.g16.lo` only. Written in one batch: `ktest-fleet` + `ktest-fleet-issuer-bootstrap` in stormcert-server.toml, exact stage checks, ktest-fleet-policy.sh, the shared stormcert-policies.lib.sh, SECURITY.md and FORGE.md (the issuer pair's steps).
- stormcert's README recipe for the bootstrap has no matches.subjectPattern: as written it would refuse every other client pair an admin files on `root` (a matching deny wins). Scoped here; to report on stormcert#223.
- Round: one sc-build `ONLY=rustkube-apiserver` stage. Then stage rustkube-apiserver. On forge1, the master's: a release carrying it, the issuer pair, ktest enrols a node.
- VM PASS sc-build-1cc0f4b6e3 (b5eb6ac, stormcert 537490f, SC_TOOLS kube-apiserver,fastetcd), first round: exact policy list, both seeded at start, ktest-fleet-policy, named-client-policies (revoke now 201) and sqlair-signer PASS. Stage rustkube-apiserver requested (c2a71378fc74).
- Shipped, proof on forge1: stormcert's start line names ktest-fleet-issuer-bootstrap. Waiting on an install or parking is refused (#2022), and stormcos's epic takes no code-complete. The issuer pair is an admin's step on forge1 afterwards (FORGE.md), recorded on ktest#48; the engine's side is stormblock#857. forge1's next release also needs #187's fixes.

### 2026-12-29 — #1723 (P0): shipped, proof on forge1

- No code left. 14.30's apiserver image (2fa3522) has 4eac8d8. pvetest1 on 14.30: the engine read the list after the install and after the reboot. forge1 still answers 403 (old release).
- The owner's "upgrade forge1 to 14.30" (13:26Z) predates stormblock#880 (15:24Z, P0). Recommended on the issue: a forge1 admin applies the four RBAC objects now, no upgrade. Shipped with proof `on forge1 syslog:revoked clients: the list read`; the named client itself is stormblock#856.

### 2026-12-29 — #1828 (P0): closed, resolved by stormcentral#2327

- 14.30 and 14.30-flowsdn composed 12-22 with stormipmi-data 8250493b5330 (f77591d), the same image as 14.19, chosen by the wave without a pick. fedora went forward (4589bd1 → 4b05db5). No code change.
- #1827 (fedora) stays open: its later refusals are another cause. fedora db283b788489 was made from registry 48bd5f102d54, and 14.30 composed by picking both. (Corrected the same day: no rebuild or pick is needed now, see #1827 below.)

### 2026-12-29 — #1827 (P0): closed, the fedora/registry refusal is cleared

- Three causes in turn: the old forge's images (stormcentral#2327), then restages that never recorded the new registry (stormcentral#2408), both fixed. fedora db283b788489 now records the newest usable stage image of registry (507a00a8fd5e), stormblock, stormdrive, sc and fedora-base. No wave has run since, so not seen in a compose.
- fedora has only links to sbregistry, stormblock and stormdrive (#823), so the rule compares images it does not contain. It can refuse again when a `tree` registry image is the newest. Filed stormcentral#2574. No stormcos change: the recipe already reads only sc.

### 2026-12-29 — #1835 (P0): closed, kernel 7.3.10 images exist; the set is at 7.3.11

- All four had images for 7.3.10-300.fc45; no code needed. gpu and misc bf6e47a85821 (12-22; the kernel is in their provenance), qemu 6ec954c3a7b7 and passt 9970ff956538 (same bytes, "fits" 7.3.10). 14.30 carries modules, qemu and passt on 7.3.10, and pvetest1 booted it. No node carries gpu or misc.
- It did not close itself: a stage asked for `modules` seals gpu and misc without `kernel:nvr`, and qemu/passt's `also_kernels` is not counted. Both on stormcentral#1878. #1000 and #1004 are stuck for the same reasons.
- The set moved to 7.3.11 on 12-25; all four have images for it too (gpu, misc 23f7a3fd0182; the same qemu and passt). #1837 is its issue.

### 2026-12-29 — #1837 (P0): closed, qemu and passt fit kernel 7.3.11

- qemu 6ec954c3a7b7 and passt 9970ff956538 were restaged for 7.3.11-300.fc45: the same bytes, recorded in `also_kernels`, which compose accepts (14.30 took qemu that way). modules, vmlinuz, gpu, misc and an initramfs exist for it too. No code, no build. No release carries 7.3.11 yet, so nothing has run on it. It did not close itself for stormcentral#1878.

### 2026-12-29 — #1842 (P0): forge1's log volume full

- Cause here: stormcert.toml (made from config.toml before stormd_log_limits) had no limits, so ~60 one-shots kept stormd's default 10 runs each on 64 MiB. The master freed 43 MiB by hand.
- Code: limits in every stormd config (last 3 runs); rustkube-apiserver-logs and rustkube-node-logs at 1 GiB; the other 19 `-logs` grow to 1 GiB (engine policy), because compose counts a log blank at full size (22 GiB would not fit the pve disk); kubelet cap 768Mi; spec check rule 8; #1049's two data policies merged from wip/1049-grow (its hold, forge's engine, is gone).
- Round at 5b2f9c2 passed. Staged: rustkube-apiserver 5992946eb088, rustkube-node 399b54ba2b74. The two 1 GiB blanks were built and dropped as "unchanged" (one digest for every blank): stage_record now adds a blank's size; stormcentral#2596 for its side.
- Round at bf760d5 passed; both logs blanks sealed at 1 GiB (700ad3ad31a8). Marked shipped, proof on forge1's syslog (`adopting … rustkube-apiserver-logs (1.0 GB)`). The master's: a release with the four images picked together, and growing forge1's two volumes by PATCH until then.
- Not ours: a byte and age cap in stormd (stormd#121), the 80 % alert to the master (stormcentral#2575), the 13:28Z thin leg, which failed during the engine's stop (stormblock#881).

### 2026-12-29 — #1049 again: a grow never reaches a node's own filesystem

- Read from forge1's syslog: 2,622 grows in 30 days, `no ublk device here; … not mounted where the engine sees it`; ironprom-data over 24 TB with a 451 MiB ext4. `grow_volume` reads `exports`; image volumes are in `adopted`. Filed stormblock#883.
- registry-data's and ironprom-data's policies taken off main (added by #1842's 236d3b0): they would promise the pool away. The logs policies stay (cap 1 GiB, rule 8).
- Branch `wip/1049-data-grow`: policies for every service's data volume, and the check that each has one. Merge when a release's stormblock has #883; then the proof: a 64M data volume filled past 80 % on a pve install has a larger **filesystem** after.
- #1842's by-hand PATCH for forge1 withdrawn on the issue: it would not make room.

### 2026-12-29 — #1665 (P1): the control plane's content into the root, steps 2 and 4

- Step 2: `deploy/stormcert/{config,stormcert-server}.toml` (out of the heredocs), `lay_cert_plane` for the apiserver image (old and new recipe output identical), `lay_root_cert_plane` for the root; the stormcert unit binds it over `/etc/stormd`. A flag stormcert needs newly must raise the root's ships-with on rustkube-apiserver.
- Step 4: `lay_control_plane_pods`, inert until stormcentral#1859 mounts the rustkube images for the stormpump stage.
- Test: `deploy/test/cert-plane.sh` (also run by stage-build.sh on the staged images).
- Merged 99132c9; full stage PASS; staged golden-stormpump-e2a126f80f24, rustkube-apiserver unchanged (5992946eb088: the same content).
- Step 3 on `wip/1665-stormcert-image` (PASS): a `stormcert` release member at /pallets/stormcert. Merge once stormcert's image exists, with a ships-with on it. Its recipe needs no stormd, so it does not wait on stormcentral#1846; the master builds it (asked on stormcentral#1836).
- Left: stormcentral#1859 (the rustkube inputs), a release on pve, the master's flip of the rustkube row (needs stormcentral#1846), then delete the rustkube section and its golden_needs/RUSTKUBE_SRC lines.

### 2026-12-29 — #1841 (P1): carry the cloudid golden, not started (cloudid#5)

- `wip/1841-cloudid` (fb4cf64): image.toml member, slab golden and `carried` line, stage-build's carried list, OPTIONS.md, SECURITY.md (8090), CHANGELOG. VM PASS sc-build-692cfd6bcb (slab-fits, cmdline-fits, derived-volumes, ONLY=stormpump stage). No stormfw change: no rule names 8090.
- NOT merged: compose refuses every release for a member that has no golden and no `start = false` row. The registration is the master's: stormcentral#2607.
- Then: merge, stage stormpump, `shipped`. The pod on forge1 is cloudid#5's (apply its deploy/cloudid.yaml after the release).

### 2026-12-29 — #942 (P2): SMR speed, measured after stormblock#723

- Table in docs/SPEED.md. Dell flow-over 14 → 40 MB/s, install 500 → 539 s; X9 (one sample, 14.13) 15 → 12 MB/s, 483 → 849 s. n is small on the old side (Dell 1) and on the new X9 side (1).
- Dell: ~90 s lost per boot between loader and kernel, ends with the 90 s console watchdog. Filed stormcentral#2609 (is it our SOL capture? one reboot without it decides).
- Not measured: the carry (needs a keep-data install on an SMR machine; stormblock#723's proof waits for that line on an X9).
- Next: after stormcentral#2609, correct the Dell's times or move it to stormuefi; X9's 307 s workloads phase and slow flow-over need a second sample.

### 2026-12-29 — #1667 (P2): the stormpump root takes stormpump-bin
- Main d028e4a: `lay_stormpump_bin` copies the checked tree; mounted at `$STAGE_IN/stormpump-bin`, else made by stormpump's own `deploy/build-image.sh`. Key = its content. The glibc build, both ldd loops and /lib64's content are gone: PID 1 and stormport are static musl on x86_64 too.
- PASS sc-build-53f1dc2383 (`stormpump-bin.sh`, `only-guards.sh`): same 285 paths both ways, booted in KVM as PID 1. Not yet on a node.
- Left: the `stormpump-bin` row (tree) and `stage_inputs("stormpump")` in stormcentral#1859; then one stage from the mounted golden, and a node's boot of a release with it; then close.

### 2026-12-29 — #1666 (P2): the mirror-namespace map into the root
- The root carries the map; boot.d's rustkube-node binds it ro at /etc/kubernetes. The image's own copy stays until the flip (harmless: bound over).
- The flip waits on stormcentral#1846, and on rustkube-node#480: its recipe lacks `--node-log-max-size 768Mi` (#1842) and a `@@SHIPS_WITH rustkube-node stormpump@>=golden-stormpump-159a75737f51`. Both asked there.
- PASS sc-build-05607c5bff at 1b62be0 (both stages, projects.sh, root-writes.sh). It found cni-dhcp (#913) mapped to a project nobody ships: now storm-node, and every stormpump stage runs projects.sh. Not yet on a node.
- After the flip: delete the rustkube-node section, its `golden_needs` line, `RUSTKUBE_NODE_SRC`, the preflight row, and the stage test's rustkube-node block.

### 2026-12-30 — #1049 (P1): the data volumes' grow policies, on main
- stormblock#883 is fixed (4d2a65d). Merged wip/1049-data-grow: 64 MiB service data volumes to 4G by 1G, ironprom-data 32G by 2G, registry-data 1T by 8G; the check refuses a service data volume with none. The stormpump golden needs `stormblock@>=golden-stormblock-e4da8f916d11`, the first engine with #883.
- log-volumes.sh grows a mounted 64 MiB ext4 to 1 GiB, then 4 GiB.
- PASS sc-build-4515b3637a at 05c1344. Staged golden-stormpump-af24378faab7. Shipped; the proof is forge1's ironprom-data (451 MiB ext4, 86 % full) reading 2 GB or more after its next install.
- Left: a release with both (blocked by stormuefi#99). The fill test on a pve install is stormblock-test#8: a 64 MiB data volume filled past 80 % shows `VolumeFilling` and its **mounted ext4** is larger after. Columns in `sc get volumes`: sc#34.

### 2026-12-30 — #1455 (P2): service volumes born claimed
- Its holds are gone: stormcentral#1540 passes owners, forge1's engine is 24.47.0 (>= 24.39.0). Merged wip/1455-owner, plus sectionsystems (3), stormfw, stormcert-escrow, control-data. Rule 9 of check-image-spec.py derives every owner from projects.py; add-component.py writes owner and grow.
- PASS sc-build-be248246b3 at 00c64c4. Shipped; the proof is any pve node's cadvisor-logs carrying `storm.io/owner-kind=Service`. Releases are blocked by stormuefi#99.

### 2026-12-30 — #1834 (pegged pvetest1): CPU seen from outside, polling cut
- Cause was stormcentral#2397 + stormpump#351 (five leftover collectors, killed 12-21). Here: node-cpu.sh, check-metrics CPU lines, node-cpu-view.sh.
- Filed: ironprom#96 (alerts), stormcentral#2617 (read ironprom), stormconsole#414 (charts), stormblock-registry#320 (catalog cache), stormblock#886 (publisher pages only 500: 17 failed creates/s on forge1). Existing: rustkube-node#407 (names), rustkube#408 (the 401 loop), stormblock#329 (who polls volumes, about 2.3/s, still unknown).
- Left: those shipping, then node-cpu.sh and check-metrics on a node.
- PASS sc-build-e3298ed5d6 at 962d499 (check-metrics-nic.sh was stale since #143 and #64, fixed).
