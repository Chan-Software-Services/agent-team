reasons! {
    EffectReason {
        EffectDoneAlready(String) as (key) => "effect_done_already", Refused, |formatter| {
            write!(formatter, "effect {key} is done already")
        };
        EffectNoClaimStanding(String) as (key) => "effect_no_claim_standing", Refused, |formatter| {
            write!(formatter, "effect {key} has no claim standing")
        };
    }
}
