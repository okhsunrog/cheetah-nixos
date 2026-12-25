//! cheetah-finger: the fingerprint sensor under the panel, for the lock screen (docs/fingerprint.md).

mod binderfs;
mod bridge;
mod rules;
mod serve;
#[cfg(test)]
mod tests;

use std::path::Path;
use std::process::ExitCode;

const USAGE: &str = "\
cheetah-finger serve                  one request of the lock screen, on standard input
cheetah-finger binderfs DIR NAME...   makes binder devices in a mounted binderfs";

fn main() -> ExitCode {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let args: Vec<_> = args.iter().map(String::as_str).collect();
    let done = match args[..] {
        ["serve"] => serve::serve(&serve::Places::default()),
        ["binderfs", directory, ref names @ ..] if !names.is_empty() => {
            names.iter().try_for_each(|n| binderfs::add(Path::new(directory), n).map_err(|e| format!("{n}: {e}")))
        }
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match done {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("cheetah-finger: {e}");
            ExitCode::FAILURE
        }
    }
}
