use std::collections::HashMap;
use std::fmt;
use std::hash::Hash;
use std::sync::Arc;

use crate::error::{Error, MachineReason};

pub struct Store<K, V> {
    keys: Vec<Arc<K>>,
    values: Vec<V>,
    index: HashMap<Arc<K>, usize>,
}

impl<K: Eq + Hash, V> Store<K, V> {
    #[must_use]
    pub fn new() -> Store<K, V> {
        Store {
            keys: Vec::new(),
            values: Vec::new(),
            index: HashMap::new(),
        }
    }

    #[must_use]
    pub fn get(&self, key: &K) -> Option<&V> {
        self.index.get(key).and_then(|&at| self.values.get(at))
    }

    pub fn get_mut(&mut self, key: &K) -> Option<&mut V> {
        self.index.get(key).and_then(|&at| self.values.get_mut(at))
    }

    pub fn put(&mut self, key: K, value: V) {
        if let Some(held) = self.get_mut(&key) {
            *held = value;
            return;
        }
        let key = Arc::new(key);
        self.index.insert(Arc::clone(&key), self.values.len());
        self.keys.push(key);
        self.values.push(value);
    }

    pub fn keys(&self) -> impl Iterator<Item = &K> {
        self.keys.iter().map(AsRef::as_ref)
    }

    #[must_use]
    pub fn values(&self) -> &[V] {
        &self.values
    }

    pub fn iter(&self) -> impl Iterator<Item = (&K, &V)> {
        self.keys().zip(self.values.iter())
    }

    #[must_use]
    pub fn len(&self) -> usize {
        self.values.len()
    }

    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.values.is_empty()
    }
}

impl<K: Eq + Hash, V> Default for Store<K, V> {
    fn default() -> Store<K, V> {
        Store::new()
    }
}

impl<K, V: Clone> Clone for Store<K, V> {
    fn clone(&self) -> Store<K, V> {
        Store {
            keys: self.keys.clone(),
            values: self.values.clone(),
            index: self.index.clone(),
        }
    }
}

impl<K: Eq + Hash, V: PartialEq> PartialEq for Store<K, V> {
    fn eq(&self, other: &Store<K, V>) -> bool {
        self.keys == other.keys && self.values == other.values
    }
}

impl<K: Eq + Hash, V: Eq> Eq for Store<K, V> {}

impl<K: fmt::Debug + Eq + Hash, V: fmt::Debug> fmt::Debug for Store<K, V> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.debug_map().entries(self.iter()).finish()
    }
}

pub fn stepped<S, R>(
    machine: &'static str,
    from: Option<&'static str>,
    input: &'static str,
    answer: Option<Result<S, R>>,
    refused: impl FnOnce(R) -> Error,
) -> Result<S, Error> {
    match answer {
        Some(Ok(state)) => Ok(state),
        Some(Err(refusal)) => Err(refused(refusal)),
        None => Err(Error::from(MachineReason::NoTableRow {
            machine,
            from: from.unwrap_or("no state"),
            input,
        })),
    }
}
