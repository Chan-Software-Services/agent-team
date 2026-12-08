use team_model::error::Error;

use crate::not_built;

pub fn add() -> Result<u8, Error> {
    Err(not_built("team owe add"))
}

pub fn done() -> Result<u8, Error> {
    Err(not_built("team owe done"))
}

pub fn renew() -> Result<u8, Error> {
    Err(not_built("team owe renew"))
}
