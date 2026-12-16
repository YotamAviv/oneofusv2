function streamRef(db, issuerToken, streamName) {
  return db.collection(issuerToken).doc(streamName);
}
function statementsRef(db, issuerToken, streamName) {
  return streamRef(db, issuerToken, streamName).collection('statements');
}
const statementPrefix = 'net.one-of-us';

// This code is deployed as each of these projects.
const EXPORT_URLS = {
  'one-of-us-net': 'https://export.one-of-us.net',
  'karennet-e4291': 'https://export.karennet.net',
  'karennet': 'https://export.karennet.net', // emulator
};

/** This server's public export URL: what a home statement stored here must name. */
function myExportUrl() {
  const url = EXPORT_URLS[process.env.GCLOUD_PROJECT];
  if (!url) throw new Error(`No export URL for project ${process.env.GCLOUD_PROJECT}`);
  return url;
}
module.exports = { streamRef, statementsRef, statementPrefix, myExportUrl };
