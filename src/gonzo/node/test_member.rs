// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A leader and the machines that joined it, all on this one.

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use hegel::TestCase;
use hegel::generators as gs;

use protos::build::bazel::remote::execution::v2::{ActionResult, OutputFile};
use reapi_cas::{ContentDigest, Digest, DigestFn};
use reapi_exec::{Blob, Blobs as _};
use reflink_cache::Held;
use storage::Store as _;

use crate::test_node::{MIB, blob, quiet};
use crate::{Attending, LeaderService, Member, MemberOptions, Node};

const F: DigestFn = DigestFn::Sha256;

async fn endpoint(protocols: &[mesh::Protocol], key: mesh::SecretKey) -> mesh::Endpoint {
    let (preset, transport) = (iroh_dial::Global::none(), mesh::Transport::default());
    mesh::bind_hosts(protocols, key, preset, &transport)
        .await
        .unwrap()
}

struct Leader {
    node: Arc<Node>,
    endpoint: mesh::Endpoint,
    key: mesh::JoinKey,
    _dir: tempfile::TempDir,
}

impl Leader {
    async fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let node = Node::open(dir.path(), quiet()).await.unwrap();
        let endpoint = endpoint(&[mesh::NODES, mesh::PEERS], mesh::SecretKey::generate()).await;
        let key = mesh::JoinKey::generate();
        let peer_key = mesh::JoinKey::generate();
        let keys = |key: &mesh::JoinKey| tokio::sync::watch::Sender::new(vec![key.clone()]);
        let mut streams = mesh::serve_hosts(
            endpoint.clone(),
            vec![
                (mesh::NODES, keys(&key).subscribe()),
                (mesh::PEERS, keys(&peer_key).subscribe()),
            ],
        );
        tokio::spawn(peer::serve(streams.pop().unwrap(), node.clone()));
        let service = LeaderService::new(node.clone(), endpoint.clone(), peer_key);
        tokio::spawn(dial9_tonic::serve_traced(
            streams.pop().unwrap(),
            tonic::service::Routes::new(service.server()).prepare(),
            dial9::Dial9TokioHandle::disabled(),
            std::future::pending(),
        ));
        Leader {
            node,
            endpoint,
            key,
            _dir: dir,
        }
    }

    /// Wait until the leader no longer counts on `machine`.
    async fn misses(&self, machine: &Machine) {
        let id = index::NodeId(*machine.endpoint.id().as_bytes());
        while self.node.hot.catalog.is_live(&id) {
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    }

    async fn get(&self, data: &Bytes) -> Option<Bytes> {
        let digest = ContentDigest::compute(F, data);
        self.node.cas_get_blob(&digest).await.unwrap()
    }

    async fn put(&self, data: &Bytes) {
        let digest = ContentDigest::compute(F, data);
        let blobs = vec![(digest, data.clone())];
        self.node.cas_put_verified_blobs(blobs).await.unwrap();
    }
}

/// A machine with a member, which can leave and return.
struct Machine {
    dir: tempfile::TempDir,
    endpoint: mesh::Endpoint,
    member: Arc<Member>,
    joined: Option<(iroh::endpoint::Connection, Attending)>,
}

async fn open(dir: &Path, id: mesh::EndpointId) -> Arc<Member> {
    let mut options = MemberOptions::new("a machine".into(), 1 << 40);
    options.cool = Duration::from_secs(24 * 60 * 60);
    Member::open(dir, id, options).await.unwrap()
}

impl Machine {
    async fn new(leader: &Leader) -> Self {
        let endpoint = endpoint(&[mesh::PEERS], mesh::SecretKey::generate()).await;
        let dir = tempfile::tempdir().unwrap();
        let member = open(dir.path(), endpoint.id()).await;
        let mut machine = Machine {
            dir,
            endpoint,
            member,
            joined: None,
        };
        machine.serve();
        machine.join(leader).await;
        machine
    }

    fn serve(&self) {
        let hosts = vec![(mesh::PEERS, self.member.peer_keys())];
        let streams = mesh::serve_hosts(self.endpoint.clone(), hosts).pop();
        tokio::spawn(peer::serve(streams.unwrap(), self.member.clone()));
    }

    async fn join(&mut self, leader: &Leader) {
        let address = iroh_utils::dialable_addr(&leader.endpoint);
        let conn = mesh::join(&self.endpoint, mesh::NODES, address, &leader.key)
            .await
            .unwrap();
        let channel = mesh::channel(conn.clone(), &mesh::Transport::default());
        let attending = self.member.attend(channel, &self.endpoint).await.unwrap();
        self.joined = Some((conn, attending));
    }

    async fn leave(&mut self, leader: &Leader) {
        if let Some((conn, attending)) = self.joined.take() {
            drop(attending);
            conn.close(0u32.into(), b"");
            leader.misses(self).await;
        }
    }

    /// Stop, lose what `lose` says, and start again with what is left.
    async fn restart(&mut self, leader: &Leader, lose: impl FnOnce(&Path)) {
        self.leave(leader).await;
        self.endpoint.close().await;
        self.member.close().await.unwrap();
        let key = self.endpoint.secret_key().clone();
        lose(self.dir.path());
        self.endpoint = endpoint(&[mesh::PEERS], key).await;
        self.member = open(self.dir.path(), self.endpoint.id()).await;
        self.serve();
        self.join(leader).await;
    }

    /// Store `data` as a worker here does an output.
    async fn make(&self, data: &Bytes) -> Digest {
        let digest = F.digest(data);
        let output = self.dir.path().join(digest.hex());
        std::fs::write(&output, data).unwrap();
        let blobs = vec![(digest, Blob::File(output.clone()))];
        self.member.write_blobs(F, blobs).await.unwrap();
        if output.exists() {
            std::fs::remove_file(output).unwrap();
        }
        digest
    }

    async fn get(&self, data: &Bytes) -> Option<Bytes> {
        let digest = F.digest(data);
        match self.member.read_blobs(F, &[digest]).await {
            Ok(mut blobs) => blobs.remove(&digest),
            Err(e) => {
                assert_eq!(reapi_exec::missing(&e), Some(&[digest][..]), "{e:#}");
                None
            }
        }
    }

    fn held(&self, data: &Bytes) -> Option<Held> {
        self.member.files().has(F, &F.digest(data))
    }

    async fn evict(&self, data: &Bytes) {
        assert_eq!(self.held(data), Some(Held::Clean));
        let digest = F.digest(data);
        self.member.files().discard(F, &digest).await.unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn outputs_stay_where_they_are_made_until_others_want_them() {
    let leader = Leader::new().await;
    let (a, b) = (Machine::new(&leader).await, Machine::new(&leader).await);
    for data in [blob(1, 10), blob(2, 9000), blob(3, 5 * MIB + 1)] {
        a.make(&data).await;
        let digest = F.digest(&data);
        if data.len() > index::INLINE_MAX {
            assert_eq!(a.held(&data), Some(Held::Dirty));
            assert_eq!(leader.node.hot.files.has(F, &digest), None);
        }
        assert_eq!(b.member.find_missing(F, &[digest]).await.unwrap(), []);
        assert!(b.get(&data).await.as_ref() == Some(&data));
        // Straight from `a`, that is.
        assert_eq!(leader.node.hot.files.has(F, &digest), None);
        assert!(leader.get(&data).await.as_ref() == Some(&data));
        // What another machine has is not taken again.
        b.make(&data).await;
        assert_ne!(b.held(&data), Some(Held::Dirty));
    }
    // Nor what the leader has.
    let data = blob(4, 9000);
    leader.put(&data).await;
    let digest = F.digest(&data);
    assert_eq!(a.member.find_missing(F, &[digest]).await.unwrap(), []);
    a.make(&data).await;
    assert_eq!(a.held(&data), None);

    let absent = blob(9, 9000);
    let digest = F.digest(&absent);
    assert_eq!(a.member.find_missing(F, &[digest]).await.unwrap(), [digest]);
    assert_eq!(a.get(&absent).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn members_read_what_the_leader_has_however_it_has_it() {
    let leader = Leader::new().await;
    let a = Machine::new(&leader).await;
    let blobs = [
        Bytes::new(),
        blob(1, 10),
        blob(2, 9000),
        blob(3, 20 * MIB + 3),
    ];
    for data in &blobs {
        leader.put(data).await;
        assert!(a.get(data).await.as_ref() == Some(data));
    }
    leader.node.hot.pack_all().await.unwrap();
    for data in &blobs[2..] {
        a.evict(data).await;
        let digest = F.digest(data);
        leader.node.hot.files.discard(F, &digest).await.unwrap();
        assert!(a.get(data).await.as_ref() == Some(data));
    }
    // Into files, as inputs are, with one that is not there.
    let path = |n: usize| a.dir.path().join(format!("input{n}"));
    let digests = blobs.iter().map(|data| F.digest(data));
    let mut inputs: Vec<_> = digests.enumerate().map(|(n, d)| (d, path(n))).collect();
    a.member.read_to_files(F, inputs.clone()).await.unwrap();
    for (n, data) in blobs.iter().enumerate() {
        assert!(std::fs::read(path(n)).unwrap() == *data);
        std::fs::remove_file(path(n)).unwrap();
    }
    let absent = Digest::new([9; 32], 5);
    inputs.push((absent, path(9)));
    let e = a.member.read_to_files(F, inputs).await.unwrap_err();
    assert_eq!(reapi_exec::missing(&e), Some(&[absent][..]));
}

#[tokio::test(flavor = "multi_thread")]
async fn what_a_member_packed_outlives_it() {
    let leader = Leader::new().await;
    let mut a = Machine::new(&leader).await;
    let mut blobs: Vec<Bytes> = (0..50).map(|n| blob(n, 9000 + usize::from(n))).collect();
    // One in a pack stored at once, and one in many parts.
    blobs.extend([blob(60, 17 * MIB), blob(61, 120 * MIB + 5)]);
    for data in &blobs {
        a.make(data).await;
    }
    a.member.offload().await.unwrap();
    assert_eq!(a.member.files().usage().dirty_files, 0);
    a.leave(&leader).await;
    for data in &blobs {
        assert!(leader.get(data).await.as_ref() == Some(data));
    }
    a.join(&leader).await;
    for data in &blobs {
        a.evict(data).await;
        assert!(a.get(data).await.as_ref() == Some(data));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn results_count_only_while_their_outputs_can_be_read() {
    let leader = Leader::new().await;
    let mut a = Machine::new(&leader).await;
    let data = blob(1, 9000);
    let result = ActionResult {
        output_files: vec![OutputFile {
            path: "file".into(),
            digest: Some(a.make(&data).await.to_proto()),
            ..Default::default()
        }],
        ..Default::default()
    };
    let action = ContentDigest::compute(F, b"an action");
    let node = &leader.node;
    assert!(node.put_action_result(&action, &result).await.unwrap());
    assert!(node.action_result(&action).await.unwrap().is_some());

    a.leave(&leader).await;
    assert_eq!(node.action_result(&action).await.unwrap(), None);
    assert_eq!(leader.get(&data).await, None);
    a.join(&leader).await;
    assert!(node.action_result(&action).await.unwrap().is_some());

    // Its disk is wiped, and it says so when it is back.
    a.restart(&leader, |dir| {
        std::fs::remove_dir_all(dir.join("files")).unwrap();
    })
    .await;
    assert_eq!(node.action_result(&action).await.unwrap(), None);
    a.make(&data).await;
    assert!(node.action_result(&action).await.unwrap().is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_without_its_leader_says_so_and_keeps_its_files() {
    let leader = Leader::new().await;
    let mut a = Machine::new(&leader).await;
    let data = blob(1, 9000);
    a.make(&data).await;
    a.leave(&leader).await;
    let digest = F.digest(&data);
    a.member.find_missing(F, &[digest]).await.unwrap_err();
    a.member.offload().await.unwrap_err();
    assert_eq!(a.held(&data), Some(Held::Dirty));

    // Another leader's store has nothing to do with the last one's.
    let clean = blob(2, 9000);
    a.join(&leader).await;
    leader.put(&clean).await;
    a.get(&clean).await.unwrap();
    a.leave(&leader).await;
    let other = Leader::new().await;
    a.join(&other).await;
    assert_eq!(other.get(&data).await, Some(data));
    assert_eq!(other.get(&clean).await, None);
    a.make(&clean).await;
    assert_eq!(other.get(&clean).await, Some(clean));
}

#[tokio::test]
async fn a_leaders_directory_is_not_a_members() {
    let dir = tempfile::tempdir().unwrap();
    let node = Node::open(dir.path(), quiet()).await.unwrap();
    node.close().await.unwrap();
    let id = mesh::SecretKey::generate().public();
    let opened = Member::open(dir.path(), id, MemberOptions::new("m".into(), 1 << 30)).await;
    assert!(opened.is_err());
}

/// A machine that returns does not take over what was made again without it,
/// which then is there whether that machine is or not.
#[tokio::test(flavor = "multi_thread")]
async fn a_returning_machine_does_not_take_blobs_over() {
    let leader = Leader::new().await;
    let (mut a, b) = (Machine::new(&leader).await, Machine::new(&leader).await);
    let (on_leader, on_b) = (blob(1, 9000), blob(2, 9000));
    for data in [&on_leader, &on_b] {
        a.make(data).await;
    }
    a.leave(&leader).await;
    leader.put(&on_leader).await;
    b.make(&on_b).await;
    a.join(&leader).await;
    a.leave(&leader).await;
    for data in [&on_leader, &on_b] {
        assert!(leader.get(data).await.as_ref() == Some(data));
        assert!(b.get(data).await.as_ref() == Some(data));
    }

    // Its copies are still sent, and do no harm.
    a.join(&leader).await;
    a.member.offload().await.unwrap();
    for data in [&on_leader, &on_b] {
        assert_ne!(a.held(data), Some(Held::Dirty));
        assert!(b.get(data).await.as_ref() == Some(data));
    }
}

/// Whatever two members and their leader do, in any order: each reads the
/// right bytes of whatever can be read, and nothing else is said to be
/// there.
#[hegel::test(test_cases = 25, database = None)]
fn machines_agree_on_what_is_there(tc: TestCase) {
    /// Where a blob is known to be.
    #[derive(Clone, Copy, Debug, PartialEq)]
    enum At {
        Nowhere,
        Member(usize),
        /// Packed or in the index, or a file of the leader's.
        Leader,
    }

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let blobs: Vec<Bytes> = [10, 5000, 70_000, MIB + 9]
            .into_iter()
            .enumerate()
            .map(|(n, len)| blob(n as u8, len))
            .collect();
        let leader = Leader::new().await;
        let mut machines = [Machine::new(&leader).await, Machine::new(&leader).await];
        let mut at = vec![At::Nowhere; blobs.len()];
        let there = |at: At, machines: &[Machine; 2]| match at {
            At::Nowhere => false,
            At::Member(m) => machines[m].joined.is_some(),
            At::Leader => true,
        };
        for _ in 0..tc.draw(gs::integers::<usize>().min_value(1).max_value(25)) {
            let n = tc.draw(gs::integers::<usize>().max_value(blobs.len() - 1));
            let m = tc.draw(gs::integers::<usize>().max_value(1));
            let data = &blobs[n];
            let connected = machines[m].joined.is_some();
            match tc.draw(gs::integers::<u8>().max_value(9)) {
                0..=2 if connected => {
                    machines[m].make(data).await;
                    if data.len() <= index::INLINE_MAX {
                        at[n] = At::Leader;
                    } else if !there(at[n], &machines) {
                        at[n] = At::Member(m);
                    }
                }
                3 => {
                    leader.put(data).await;
                    if !there(at[n], &machines) {
                        at[n] = At::Leader;
                    }
                }
                4 if connected => {
                    // Also what it made that is now known elsewhere.
                    for (at, data) in at.iter_mut().zip(&blobs) {
                        if machines[m].held(data) == Some(Held::Dirty) {
                            *at = At::Leader;
                        }
                    }
                    machines[m].member.offload().await.unwrap();
                    for data in &blobs {
                        assert_ne!(machines[m].held(data), Some(Held::Dirty));
                    }
                }
                5 => machines[m].leave(&leader).await,
                6 if !connected => {
                    machines[m].join(&leader).await;
                    for (at, data) in at.iter_mut().zip(&blobs) {
                        // It has a file others gave up on it for, unless
                        // somebody has made it again.
                        let dirty = machines[m].held(data) == Some(Held::Dirty);
                        if dirty && !there(*at, &machines) {
                            *at = At::Member(m);
                        }
                    }
                }
                7 if machines[m].held(data) == Some(Held::Clean) => {
                    machines[m].evict(data).await;
                }
                _ if connected => {
                    let read = machines[m].get(data).await;
                    // A copy that was kept is as good.
                    if read.is_some() || there(at[n], &machines) {
                        assert!(read.as_ref() == Some(data), "blob {n} at {:?}", at[n]);
                    }
                }
                _ => {}
            }
            for (n, data) in blobs.iter().enumerate() {
                let digest = ContentDigest::compute(F, data);
                let fresh = leader.node.cas_blobs_fresh(&[digest]).await.unwrap();
                assert_eq!(fresh, [there(at[n], &machines)], "blob {n} at {:?}", at[n]);
            }
        }
        for (n, data) in blobs.iter().enumerate() {
            if there(at[n], &machines) {
                assert!(leader.get(data).await.as_ref() == Some(data), "blob {n}");
            }
        }
    });
}
