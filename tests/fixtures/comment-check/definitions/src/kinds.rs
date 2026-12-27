pub fn a_function() {}

pub struct AStruct;

pub enum AnEnum {
    One,
}

pub union AUnion {
    one: u32,
}

pub trait ATrait {
    fn provided(&self) {}
}

pub type AnAlias = u32;

pub const A_CONST: u32 = 1;

pub static A_STATIC: u32 = 1;

macro_rules! a_macro {
    () => {};
}

pub mod outer {
    pub mod middle {
        pub fn inner() {}
    }

    pub fn nested() {}
}

pub fn loose() {
    let local = 1;
}

impl AStruct {
    pub fn method(&self) {}
}
