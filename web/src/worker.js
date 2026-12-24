// FR8: reads booking and payment events from Kafka.
// Debezium copies them from outbox_events, so this process also learns about
// changes the web app never sees, such as holds expired by a MySQL event.
const { Kafka, logLevel } = require("kafkajs");
const { env } = require("./config/env");
const { pool } = require("./db/mysql");
const { invalidate } = require("./infra/cache");
const { closeRedis } = require("./infra/redis");
const { logger } = require("./shared/logger");

const TOPICS = ["vinbnb.booking.events", "vinbnb.payment.events"];
const DEAD_LETTERS = "vinbnb.events.dlq";

// One Kafka group per handler: both receive every event and fail separately
const HANDLERS = {
  // Rooms were taken or released: search results are out of date
  "cache-invalidator": async () => invalidate("search"),
  // Stands in for an e-mail service
  "notification": async (event) => logger.info({ event }, `Notify guest: ${event.type}`),
};

class InvalidEvent extends Error {}

function readEvent(topic, message) {
  const header = (name) => message.headers?.[name]?.toString();
  let data;
  try {
    data = JSON.parse(message.value.toString());
  } catch {
    throw new InvalidEvent("the value is not JSON");
  }
  const event = { id: header("id"), type: header("event_type"), topic, key: message.key?.toString(), data };
  if (!event.id || !event.type || !data || typeof data !== "object") throw new InvalidEvent("a required field is missing");
  return event;
}

// Runs `effect` unless this consumer already handled the event. The inbox row is
// committed only after the effect succeeded, so a crash means "try again".
async function once(consumerName, eventId, effect) {
  const connection = await pool.getConnection();
  try {
    await connection.beginTransaction();
    try {
      await connection.execute("INSERT INTO consumer_inbox (consumer_name, event_id) VALUES (?, ?)", [consumerName, eventId]);
    } catch (error) {
      if (error.code !== "ER_DUP_ENTRY") throw error;
      await connection.rollback();
      return false;
    }
    await effect();
    await connection.commit();
    return true;
  } catch (error) {
    await connection.rollback().catch(() => {});
    throw error;
  } finally {
    connection.release();
  }
}

const kafka = new Kafka({ clientId: "vinbnb-worker", brokers: env.kafkaBrokers, logLevel: logLevel.ERROR });
const producer = kafka.producer();
const consumers = [];

async function stop(code) {
  await Promise.allSettled(consumers.map((consumer) => consumer.disconnect()));
  await producer.disconnect().catch(() => {});
  closeRedis();
  await pool.end().catch(() => {});
  process.exit(code);
}

async function start() {
  await producer.connect();
  for (const [name, handle] of Object.entries(HANDLERS)) {
    const consumer = kafka.consumer({ groupId: `vinbnb-${name}` });
    consumers.push(consumer);
    consumer.on(consumer.events.CRASH, ({ payload }) => {
      logger.error({ consumer: name, err: payload.error }, "Consumer crashed");
      if (!payload.restart) stop(1); // Docker starts the worker again
    });
    await consumer.connect();
    await consumer.subscribe({ topics: TOPICS, fromBeginning: true });
    await consumer.run({
      // An error thrown here (MySQL or Redis down) keeps the offset, so Kafka
      // delivers the message again. A message that can never work is set aside.
      eachMessage: async ({ topic, message }) => {
        let event;
        try {
          event = readEvent(topic, message);
        } catch (error) {
          if (!(error instanceof InvalidEvent)) throw error;
          await producer.send({ topic: DEAD_LETTERS, messages: [{
            key: message.key, value: message.value,
            headers: { ...message.headers, consumer: name, source_topic: topic, reason: error.message },
          }] });
          logger.warn({ consumer: name, topic, offset: message.offset }, `Invalid event set aside: ${error.message}`);
          return;
        }
        const done = await once(name, event.id, () => handle(event));
        logger.info({ consumer: name, eventId: event.id, type: event.type, key: event.key },
          done ? "Event processed" : "Duplicate event skipped");
      },
    });
  }
  logger.info({ consumers: Object.keys(HANDLERS) }, "Worker started");
}

for (const signal of ["SIGTERM", "SIGINT"]) process.once(signal, () => stop(0));
start().catch((error) => {
  logger.error({ err: error }, "Worker could not start");
  stop(1);
});
