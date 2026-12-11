// -*- mode: Bluespec; -*-
/**
 * The lease of the agent team: the one record on origin that says which machine runs the team,
 * its epoch fence, the steal, offline, the ledger's anchor and a draining successor.
 *
 * Two machines share one origin. Origin holds the lease and the team's ledger; each machine holds
 * its own view: the lease record it last wrote (lease.json), its fence, whether it is offline, its
 * last probe (probe.json) and the highest epoch any of its reads saw, and its local ledger.
 *
 * Ledger lines are abstract ids, each new line a fresh one, so two ledgers that diverged never
 * share a line they did not both receive; an anchor is the line count and the id of its last line
 * (its hash, abstracted), and an anchor of no lines is no anchor.
 *
 * What a machine reads from origin it reads whole and at once (read_record), and what it writes
 * it writes on the tip it read (write_record, never forced), so each action below is one read and
 * at most one write. A machine that is offline reaches no origin: its reads are unreachable, and
 * it writes nothing there.
 *
 * Effects are what a machine changes that the team sees: a lease write other than a take (renew,
 * release, anchor), a push of its ledger, and an append to its ledger (teamd's, which it refuses
 * while the machine is fenced or its own record does not say it holds the lease). A take is not an
 * effect: it is how a machine comes to act.
 *
 * A home that has never seen a lease, with no lease.json and either no probe.json or one that has
 * seen no lease commit on origin, appends freely. That is outside this model, which has no action
 * for it: team-core's Writer test a_home_where_no_lease_is_known_appends holds it.
 *
 * Every action of step is named, as quint-connect needs, and tests/lease-spec checks the seven
 * invariants at the end with Apalache, bounded at 6 steps.
 */
module lease {
  type Machine = str
  type Anchor = { lines: int, head: int }
  type Lease = { holder: str, epoch: int, held: bool, anchor: Anchor }
  // lease.json: the lease this machine last wrote.
  type Record = { holder: str, epoch: int, held: bool }
  // probe.json: a reading of origin, its lease when reachable.
  type Probe = { reachable: bool, holder: str, epoch: int, held: bool }
  // Ghost history, read only by the invariants.
  type Effect = { machine: str, kind: str, epoch: int, fenced: bool, read: int }
  type Take = {
    machine: str, epoch: int, how: str, extends: bool, heldByOther: bool, released: bool,
    anchor: Anchor
  }

  pure val MACHINES: Set[Machine] = Set("a", "b")
  pure val NOBODY: str = ""
  pure val NO_ANCHOR: Anchor = { lines: 0, head: 0 }

  /// Whether ledger l extends anchor a: it has at least a.lines lines and its line a.lines is
  /// a.head. Every ledger extends no anchor.
  pure def extends(l: List[int], a: Anchor): bool =
    a.lines == 0 or (l.length() >= a.lines and l[a.lines - 1] == a.head)

  /// The anchor of ledger l: its line count and its last line.
  pure def anchorOf(l: List[int]): Anchor =
    if (l.length() == 0) NO_ANCHOR else { lines: l.length(), head: l[l.length() - 1] }

  /// Whether p is a prefix of l, so a push of l over p is a fast-forward.
  pure def isPrefix(p: List[int], l: List[int]): bool =
    p.length() <= l.length() and l.slice(0, p.length()) == p

  // Origin.
  var lease: Lease
  var originLedger: List[int]
  // Each machine's view.
  var record: Machine -> Record
  var fenced: Machine -> bool
  var offline: Machine -> bool
  var probe: Machine -> Probe
  var readEpoch: Machine -> int
  var ledger: Machine -> List[int]
  // The next fresh ledger line.
  var nextLine: int
  // Ghost history.
  var prevEpoch: int
  var holds: Set[(str, int)]
  var effects: Set[Effect]
  var takes: Set[Take]

  /// Whether m's own view says it holds the lease: the team runs there.
  def runsHere(m: Machine): bool = record.get(m).held and record.get(m).holder == m

  /// Whether a reading of origin's lease is lost for m: its record says it holds, and origin names
  /// another holder or a higher epoch (Seen::lost in team-model's lease.rs).
  def lostOn(m: Machine, l: Lease): bool =
    runsHere(m) and (l.holder != m or l.epoch > record.get(m).epoch)

  /// Whether origin's lease, read now, is m's to act under (not_held and check in team-model's lease.rs).
  def heldBy(m: Machine): bool = lease.held and lease.holder == m and not(fenced.get(m))

  /// The probe of a reachable read.
  def readingNow: Probe = { reachable: true, holder: lease.holder, epoch: lease.epoch, held: lease.held }

  def seen(m: Machine): Machine -> int =
    readEpoch.set(m, if (lease.epoch > readEpoch.get(m)) lease.epoch else readEpoch.get(m))

  def effect(m: Machine, kind: str): Effect =
    { machine: m, kind: kind, epoch: record.get(m).epoch, fenced: fenced.get(m), read: readEpoch.get(m) }

  def effectAfterRead(m: Machine, kind: str): Effect =
    { machine: m, kind: kind, epoch: record.get(m).epoch, fenced: fenced.get(m), read: seen(m).get(m) }

  action init = all {
    lease' = { holder: NOBODY, epoch: 0, held: false, anchor: NO_ANCHOR },
    originLedger' = List(),
    record' = MACHINES.mapBy(m => { holder: NOBODY, epoch: 0, held: false }),
    fenced' = MACHINES.mapBy(m => false),
    offline' = MACHINES.mapBy(m => false),
    probe' = MACHINES.mapBy(m => { reachable: true, holder: NOBODY, epoch: 0, held: false }),
    readEpoch' = MACHINES.mapBy(m => 0),
    ledger' = MACHINES.mapBy(m => List()),
    nextLine' = 1,
    prevEpoch' = 0,
    holds' = Set(),
    effects' = Set(),
    takes' = Set(),
  }

  // Each action keeps origin's epoch history for the first invariant.
  action keepEpoch = prevEpoch' = lease.epoch

  /// A take that writes, with the anchor it leaves on the lease: the lease's own for a take and a
  /// steal, that of m's ledger for one that accepts the ledger. A released lease whose last holder
  /// is m keeps its epoch, another's takes the next, as a steal does; m's own held lease renews and
  /// keeps it. The take clears m's fence.
  action takeWrite(m: Machine, how: str, anchor: Anchor): bool = {
    val epoch = if (lease.held and lease.holder == m) lease.epoch
                else if (not(lease.held) and lease.holder == m) lease.epoch
                else lease.epoch + 1
    all {
      lease' = { holder: m, epoch: epoch, held: true, anchor: anchor },
      record' = record.set(m, { holder: m, epoch: epoch, held: true }),
      fenced' = fenced.set(m, false),
      probe' = probe.set(m, { reachable: true, holder: m, epoch: epoch, held: true }),
      readEpoch' = readEpoch.set(m, if (epoch > readEpoch.get(m)) epoch else readEpoch.get(m)),
      holds' = holds.union(Set((m, epoch))),
      takes' = takes.union(Set({
        machine: m, epoch: epoch, how: how, extends: extends(ledger.get(m), lease.anchor),
        heldByOther: lease.held and lease.holder != m, released: not(lease.held),
        anchor: anchor,
      })),
      keepEpoch,
      originLedger' = originLedger, offline' = offline, ledger' = ledger, nextLine' = nextLine,
      effects' = effects,
    }
  }

  /// A read whose decision refuses or has nothing to do: it writes probe.json, and nothing else.
  action readOnly(m: Machine): bool = all {
    probe' = probe.set(m, readingNow),
    readEpoch' = seen(m),
    keepEpoch,
    lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
    offline' = offline, ledger' = ledger, nextLine' = nextLine, holds' = holds, effects' = effects,
    takes' = takes,
  }

  /// The fence action: written first, so the guard refuses at once; the sessions stop and the
  /// timers are disabled with it.
  action fenceOn(m: Machine): bool = all {
    fenced' = fenced.set(m, true),
    probe' = probe.set(m, readingNow),
    readEpoch' = seen(m),
    keepEpoch,
    lease' = lease, originLedger' = originLedger, record' = record, offline' = offline,
    ledger' = ledger, nextLine' = nextLine, holds' = holds, effects' = effects, takes' = takes,
  }

  /// A read whose decision writes nothing: every such read that finds the lease lost fences m at
  /// once (Q3's answer), and any other writes probe.json alone.
  action readOrFence(m: Machine): bool =
    if (lostOn(m, lease)) fenceOn(m) else readOnly(m)

  /// team lease take: written when the lease is released or m's own and m's ledger extends the
  /// anchor; refused when another machine holds it (Conflict, "retry", when fresh; naming the steal
  /// when stale) or the ledger does not extend the anchor, and a refusal that reads lost fences.
  action take = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      if ((not(lease.held) or lease.holder == m) and extends(ledger.get(m), lease.anchor))
        takeWrite(m, "take", lease.anchor)
      else
        readOrFence(m),
    }
  }

  /// team lease take --steal on Daniel's terminal, the holder's name typed right: written over
  /// another machine's held lease, at the next epoch, when m's ledger extends the anchor; refused,
  /// fencing when it reads lost, when it does not.
  action steal = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      lease.held,
      lease.holder != m,
      if (extends(ledger.get(m), lease.anchor)) takeWrite(m, "steal", lease.anchor)
      else readOrFence(m),
    }
  }

  /// team lease take --steal --accept-ledger on Daniel's terminal, the holder's name and the count
  /// of m's ledger's lines both typed right: written whether or not m's ledger extends the anchor,
  /// which moves to that ledger's end. With no other machine holding the lease it is
  /// team lease take --accept-ledger.
  action stealAccepting = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      takeWrite(m, if (lease.held and lease.holder != m) "steal accepting" else "accept",
        anchorOf(ledger.get(m))),
    }
  }

  /// A successor's retried take while the holder drains (team-resume --wait's poll): the lease is
  /// held by another machine, so the take is refused as Conflict and tried again later; it reads,
  /// changes nothing on origin, and fences when it reads lost.
  action successorRetry = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      lease.held,
      lease.holder != m,
      readOrFence(m),
    }
  }

  /// team lease renew: fences on a reading that is lost; refused when the lease is not m's or m is
  /// fenced; else writes the renewal, keeping the epoch.
  action renew = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      if (lostOn(m, lease)) fenceOn(m)
      else if (not(heldBy(m))) readOnly(m)
      else all {
        effects' = effects.union(Set(effectAfterRead(m, "renew"))),
        probe' = probe.set(m, readingNow),
        readEpoch' = seen(m),
        keepEpoch,
        lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
        offline' = offline, ledger' = ledger, nextLine' = nextLine, holds' = holds, takes' = takes,
      },
    }
  }

  /// team lease release, with or without the handoff's commit: refused when the lease is not m's
  /// or m is fenced, with nothing to do when it is already released, either fencing when it reads
  /// lost; else writes
  /// it released, with the commit's anchor when given. The handoff pushes its records before it
  /// releases, and dies when that push fails, so its commit's ledger is origin's; an anchor that
  /// does not extend the lease's is refused.
  action release = {
    nondet m = MACHINES.oneOf()
    nondet withAnchor = Set(true, false).oneOf()
    val anchor = if (withAnchor) anchorOf(originLedger) else lease.anchor
    all {
      not(offline.get(m)),
      if (heldBy(m) and (not(withAnchor) or extends(originLedger, lease.anchor)))
        all {
          lease' = { holder: m, epoch: lease.epoch, held: false, anchor: anchor },
          record' = record.set(m, { holder: m, epoch: lease.epoch, held: false }),
          effects' = effects.union(Set(effectAfterRead(m, "release"))),
          probe' = probe.set(m, { reachable: true, holder: m, epoch: lease.epoch, held: false }),
          readEpoch' = seen(m),
          keepEpoch,
          originLedger' = originLedger, fenced' = fenced, offline' = offline, ledger' = ledger,
          nextLine' = nextLine, holds' = holds, takes' = takes,
        }
      else
        readOrFence(m),
    }
  }

  /// team-checkpoint: only on the holder (team lease check, which fences when it reads lost), it
  /// pushes m's ledger without force, then anchors the lease at what it pushed, renewing in the
  /// same write, when that extends the lease's anchor; a push that did not happen anchors nothing.
  action checkpoint = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      if (heldBy(m) and isPrefix(originLedger, ledger.get(m)))
        all {
          originLedger' = ledger.get(m),
          lease' = if (extends(ledger.get(m), lease.anchor))
                     { ...lease, anchor: anchorOf(ledger.get(m)) }
                   else lease,
          effects' = effects.union(
            if (extends(ledger.get(m), lease.anchor))
              Set(effectAfterRead(m, "push"), effectAfterRead(m, "anchor"))
            else Set(effectAfterRead(m, "push"))
          ),
          probe' = probe.set(m, readingNow),
          readEpoch' = seen(m),
          keepEpoch,
          record' = record, fenced' = fenced, offline' = offline, ledger' = ledger,
          nextLine' = nextLine, holds' = holds, takes' = takes,
        }
      else
        readOrFence(m),
    }
  }

  /// teamd appends a line to m's ledger while the team runs on m, refusing while m is fenced.
  /// It reaches no origin, so it runs offline too.
  action appendLine = {
    nondet m = MACHINES.oneOf()
    all {
      runsHere(m),
      not(fenced.get(m)),
      ledger' = ledger.set(m, ledger.get(m).append(nextLine)),
      nextLine' = nextLine + 1,
      effects' = effects.union(Set(effect(m, "append"))),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      offline' = offline, probe' = probe, readEpoch' = readEpoch, holds' = holds, takes' = takes,
    }
  }

  /// teamd refuses an append on m and writes nothing: m is fenced, or its own record does not say it
  /// holds the lease while that record or its probe names a holder (append_refusal in team-model's
  /// lease.rs).
  action appendRefused = {
    nondet m = MACHINES.oneOf()
    all {
      fenced.get(m) or
        (not(runsHere(m)) and (record.get(m).holder != NOBODY or probe.get(m).holder != NOBODY)),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      offline' = offline, probe' = probe, readEpoch' = readEpoch, ledger' = ledger,
      nextLine' = nextLine, holds' = holds, effects' = effects, takes' = takes,
    }
  }

  /// Pulling the team home: m's ledger fast-forwards to origin's when origin's extends it.
  action pull = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      isPrefix(ledger.get(m), originLedger),
      ledger' = ledger.set(m, originLedger),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      offline' = offline, probe' = probe, readEpoch' = readEpoch, nextLine' = nextLine,
      holds' = holds, effects' = effects, takes' = takes,
    }
  }

  /// teamd's lease watch reads the lease: a reading that is not lost is written to probe.json; an
  /// unreachable origin writes an unreachable probe and nothing else. An unfenced m's watch that
  /// reads m's own lease renewed more than 60 seconds ahead of m's clock renews it, which is the
  /// renew action here: no clock is modelled.
  action probeLease = {
    nondet m = MACHINES.oneOf()
    if (offline.get(m)) all {
      probe' = probe.set(m, { ...probe.get(m), reachable: false }),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      offline' = offline, readEpoch' = readEpoch, ledger' = ledger, nextLine' = nextLine,
      holds' = holds, effects' = effects, takes' = takes,
    } else all {
      not(lostOn(m, lease)),
      readOnly(m),
    }
  }

  /// teamd's lease watch reads a lease that is lost and runs the fence action at once.
  action fence = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      lostOn(m, lease),
      fenceOn(m),
    }
  }

  /// GitHub stops answering m: the heartbeat writes offline.
  action goOffline = {
    nondet m = MACHINES.oneOf()
    all {
      not(offline.get(m)),
      offline' = offline.set(m, true),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      probe' = probe, readEpoch' = readEpoch, ledger' = ledger, nextLine' = nextLine,
      holds' = holds, effects' = effects, takes' = takes,
    }
  }

  /// GitHub answers m again: the heartbeat removes offline.
  action comeBack = {
    nondet m = MACHINES.oneOf()
    all {
      offline.get(m),
      offline' = offline.set(m, false),
      keepEpoch,
      lease' = lease, originLedger' = originLedger, record' = record, fenced' = fenced,
      probe' = probe, readEpoch' = readEpoch, ledger' = ledger, nextLine' = nextLine,
      holds' = holds, effects' = effects, takes' = takes,
    }
  }

  action step = any {
    take,
    steal,
    stealAccepting,
    renew,
    release,
    checkpoint,
    appendLine,
    appendRefused,
    pull,
    probeLease,
    fence,
    goOffline,
    comeBack,
    successorRetry,
  }

  /// Whether a take moved the anchor to the taker's ledger, on Daniel's word.
  pure def accepts(t: Take): bool = t.how.in(Set("accept", "steal accepting"))

  // The invariants.

  /// Origin's epoch never decreases.
  val epochNeverDecreases: bool = lease.epoch >= prevEpoch

  /// At most one machine ever holds the lease at an epoch.
  val oneHolderPerEpoch: bool =
    holds.forall(h => holds.forall(g => h._2 == g._2 implies h._1 == g._1))

  /// A fenced machine makes no effect until it takes again.
  val fencedMakesNoEffect: bool = effects.forall(e => not(e.fenced))

  /// A machine that has read a higher epoch makes no effect at the lower one.
  val noEffectBelowReadEpoch: bool = effects.forall(e => e.read <= e.epoch)

  /// The anchor never names a line that origin's ledger lacks, but one that an accepting take put
  /// there.
  val anchorOnOrigin: bool =
    extends(originLedger, lease.anchor)
      or takes.exists(t => accepts(t) and t.anchor == lease.anchor)

  /// A take succeeds only on a ledger that extends the anchor, or by accepting the ledger.
  val takeExtendsAnchor: bool = takes.forall(t => t.extends or accepts(t))

  /// A successor takes a held lease only after its release or by a steal, accepting or not.
  val successorWaitsOrSteals: bool =
    takes.forall(t => t.heldByOther implies t.how.in(Set("steal", "steal accepting")))

  val allInvariants: bool = and {
    epochNeverDecreases,
    oneHolderPerEpoch,
    fencedMakesNoEffect,
    noEffectBelowReadEpoch,
    anchorOnOrigin,
    takeExtendsAnchor,
    successorWaitsOrSteals,
  }
}
