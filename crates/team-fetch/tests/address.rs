#![cfg(test)]

use std::net::Ipv4Addr;

use team_fetch::address::is_public;

const REFUSED: &[(&str, &str, &str)] = &[
    ("this network", "0.0.0.0", "0.255.255.255"),
    ("private use", "10.0.0.0", "10.255.255.255"),
    ("shared address space", "100.64.0.0", "100.127.255.255"),
    ("loopback", "127.0.0.0", "127.255.255.255"),
    ("link local", "169.254.0.0", "169.254.255.255"),
    ("private use", "172.16.0.0", "172.31.255.255"),
    ("protocol assignments", "192.0.0.0", "192.0.0.255"),
    ("documentation", "192.0.2.0", "192.0.2.255"),
    ("6to4 relay", "192.88.99.0", "192.88.99.255"),
    ("private use", "192.168.0.0", "192.168.255.255"),
    ("benchmarking", "198.18.0.0", "198.19.255.255"),
    ("documentation", "198.51.100.0", "198.51.100.255"),
    ("documentation", "203.0.113.0", "203.0.113.255"),
    ("multicast", "224.0.0.0", "239.255.255.255"),
    ("reserved and broadcast", "240.0.0.0", "255.255.255.255"),
];

const PUBLIC: &[&str] = &[
    "1.0.0.0",
    "1.1.1.1",
    "9.255.255.255",
    "11.0.0.0",
    "100.63.255.255",
    "100.128.0.0",
    "126.255.255.255",
    "128.0.0.0",
    "169.253.255.255",
    "169.255.0.0",
    "172.15.255.255",
    "172.32.0.0",
    "191.255.255.255",
    "192.0.1.0",
    "192.0.1.255",
    "192.0.3.0",
    "192.31.196.1",
    "192.52.193.1",
    "192.88.98.255",
    "192.88.100.0",
    "192.167.255.255",
    "192.169.0.0",
    "192.175.48.1",
    "198.17.255.255",
    "198.20.0.0",
    "198.51.99.255",
    "198.51.101.0",
    "203.0.112.255",
    "203.0.114.0",
    "223.255.255.255",
];

fn address(text: &str) -> Ipv4Addr {
    text.parse().expect("an IPv4 address")
}

#[test]
fn the_first_and_the_last_address_of_each_refused_range_are_not_public() {
    for (range, first, last) in REFUSED {
        assert!(!is_public(address(first)), "{range}: {first}");
        assert!(!is_public(address(last)), "{range}: {last}");
    }
}

#[test]
fn the_neighbours_of_each_refused_range_and_the_reachable_special_blocks_are_public() {
    for one in PUBLIC {
        assert!(is_public(address(one)), "{one}");
    }
}
