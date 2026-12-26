//! GRAIN1 Film Grain, a module beside the engine's Classic Grain (docs/UPSTREAM.md "Own
//! modules beside the engine (GRAIN1)"). The kernel only: the wrapper's wiring (render, export, `lt_grain_apply`) is
//! `crate::film_grain`.

pub mod apply;
pub mod model;

#[cfg(test)]
mod tests;
