use std::sync::{Condvar, Mutex, OnceLock};
use std::time::Duration;

#[derive(Default)]
struct Changes {
    generation: Mutex<u64>,
    ready: Condvar,
}
impl Changes {
    fn notify(&self) {
        let mut generation = self.generation.lock().unwrap();
        *generation = generation.wrapping_add(1);
        self.ready.notify_all();
    }
    fn wait(&self, after: u64, timeout: Duration) -> u64 {
        let (generation, _) = self
            .ready
            .wait_timeout_while(self.generation.lock().unwrap(), timeout, |current| {
                *current == after
            })
            .unwrap();
        *generation
    }
}
fn changes() -> &'static Changes {
    static CHANGES: OnceLock<Changes> = OnceLock::new();
    CHANGES.get_or_init(Changes::default)
}
pub fn notify() {
    changes().notify();
}
pub fn wait(after: u64, timeout_ms: u64) -> u64 {
    changes().wait(after, Duration::from_millis(timeout_ms.min(250)))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn notifications_are_not_lost_before_or_during_wait() {
        let changes = std::sync::Arc::new(Changes::default());
        changes.notify();
        assert_eq!(changes.wait(0, Duration::ZERO), 1);
        let waiting = changes.clone();
        let thread = std::thread::spawn(move || waiting.wait(1, Duration::from_secs(2)));
        changes.notify();
        assert_eq!(thread.join().unwrap(), 2);
        assert_eq!(changes.wait(2, Duration::from_millis(1)), 2);
    }
}
