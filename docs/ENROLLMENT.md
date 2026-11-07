# Node enrolment with forge (#486)

**Owner, 2026-10-09 (stormcentral#416):** a node proves who it is to forge
with a keypair it keeps and a certificate signing request; **forge is the
approver**; the request is a Kubernetes object; certificates rotate.

Status: **being built.** This page is how the pieces fit; each is an issue.

## The shape

1. **Key.** At first boot the node makes a keypair in its kept data
   (system-data, #456 / stormblock#355), so a reinstall keeps it. A diskless
   boot keeps it in `/run` and re-enrols every boot.
2. **Forge's trust.** The forge a node boots from leaves its CA, its
   apiserver's URL and a narrow bootstrap token in `/run/stormblock/forge/`
   (stormblock#381). The node sends nothing to an apiserver that does not
   verify against that CA.
3. **Request.** A `certificates.k8s.io/v1` `CertificateSigningRequest` on
   forge's apiserver, `signerName: storm.io/forge-node`, the node's PKCS#10 in
   `spec.request`, its identity in annotations: SMBIOS serial, every MAC, the
   TPM EK (when present), node name, release (stormcert#79, the client:
   `stormcert-agent forge-enroll`).
4. **Approval** is the CSR's own condition, set by forge's approver under an
   `EnrollmentPolicy`: auto-approve an identity match (a wiped node coming
   back), a blacklist, allow-all, allow for 12 hours; otherwise pending for a
   person, who acts with `sc csr approve|deny` (sc#23). stormcert signs as the
   signer for that name, with forge's CA and its CRL (stormcert#78).
5. **Rotation.** Certificates are short-lived (30 days by default). At ~70% the
   node files a new CSR authenticated with its current certificate; forge
   auto-approves a renewal whose identity still matches. An expired node falls
   back to the bootstrap path. The forge CA rotates with an overlap.
6. **The first node is its own forge** (stormblock#287): it makes the forge CA,
   runs the approver and signer, and enrols itself.

## Who builds what

| piece | where |
|---|---|
| forge: CSR signer, approver, records, `EnrollmentPolicy`, CRL | stormcert#78 |
| node client: key, CSR, verify, wait, store, rotate, status | stormcert#79 |
| forge's trust handed to a booting node | stormblock#381 |
| people approve: `sc csr …`, `sc enrollment …` | sc#23 |
| stormcentral views and sets policy on forge | stormcentral#416 |
| **stormcos**: run the client on every node — a unit with system-data's `identity/` (rw) and `/run/stormblock/forge` (ro), the stormcert binaries, its status in the node's metrics; a stage check | #486, after the above |

**Where stormcos stands** (#486, 10-28): the `stormcert` unit binds the host's
`/run/stormblock` read-only, so `stormcert-forge-trust` finds forge's CA in
`/run/stormblock/forge` after a claim (checked by the stage). The client,
`stormcert-forge-enroll`, runs on every node (11-06): state dir
`/system-data/identity`, idle with `no-forge` while there is no trust. Not
there yet: a node's key is kept only once that directory exists (stormcert
creates it); the TPM isn't bound in; its status is only in `status.json`, not a
metric.

**The forge side** (#490, 11-06): the roles and bearer are in the apiserver
image (`84-forge-signer.yaml`, `stormcert-forge.token`), and the server has `[forge]`:
it mints the forge CA, signs `storm.io/forge-node` and `storm.io/forge-client` CSRs,
and gives its engine the CA, a bootstrap token and, apart, the CA its apiserver's
certificate chains to. `[attestation]` stays out until the engine requires TLS
(#374): approvals go on ids alone, and stormcert warns. Not yet run on a node.
Giving the engine its trust needs stormblock v23.22.3 or later, which reviews that
`PUT /api/v1/forge/trust` as `settrust` on `forge`, the verb `stormcos:forge-trust`
holds (#837, stormblock#555). An older engine refuses it with a 403.

rustkube already serves `certificatesigningrequests` (create, approval,
status) and its controller-manager signs only the `kubernetes.io/*` signers,
so `storm.io/forge-node` is stormcert's alone.
