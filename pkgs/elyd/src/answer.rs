//! Waiting for a D-Bus call's answer on a connection whose signals are followed too.
use futures::{FutureExt, Stream, StreamExt};

/// What `answer` gives, and in order what `signals` had by then. They are read while it is awaited: once a stream is full zbus reads nothing more from its connection, the answer included.
pub async fn with_signals<T, S: Stream + Unpin>(
    answer: impl Future<Output = T>,
    signals: &mut S,
) -> (T, Vec<S::Item>) {
    let mut come = Vec::new();
    let mut answer = std::pin::pin!(answer);
    let answered = loop {
        tokio::select! {
            biased;
            Some(signal) = signals.next() => come.push(signal),
            answered = &mut answer => break answered,
        }
    };
    while let Some(Some(signal)) = signals.next().now_or_never() {
        come.push(signal);
    }
    (answered, come)
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures::SinkExt;
    use futures::channel::{mpsc, oneshot};
    use futures::executor::LocalPool;
    use futures::task::LocalSpawnExt;

    #[test]
    fn an_answer_behind_more_signals_than_the_stream_holds_comes_with_all_of_them() {
        let (mut signal, mut signals) = mpsc::channel(4);
        let (answer, answered) = oneshot::channel();
        let mut pool = LocalPool::new();
        // As zbus's reader: the next message is read once this one is in its queue.
        pool.spawner()
            .spawn_local(async move {
                for number in 0..100 {
                    signal.send(number).await.unwrap();
                }
                answer.send("answer").unwrap();
            })
            .unwrap();
        let (done, result) = oneshot::channel();
        pool.spawner()
            .spawn_local(async move {
                done.send(with_signals(answered, &mut signals).await)
                    .unwrap();
            })
            .unwrap();
        pool.run_until_stalled();
        let (answer, come) = result
            .now_or_never()
            .expect("the answer never comes")
            .unwrap();
        assert_eq!(answer, Ok("answer"));
        assert_eq!(come, (0..100).collect::<Vec<_>>());
    }
}
