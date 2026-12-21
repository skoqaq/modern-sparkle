const language = require('./language.cjs');
const moment = require('moment');

module.exports = function subscriptionInfo(h, info, now, formatBytes) {
  if (!info) return null;
  const rows = [];
  const used = Number(info.upload ?? 0) + Number(info.download ?? 0);
  const total = Number(info.total);
  if (Number.isFinite(total) && total > 0 && Number.isFinite(used) && used >= 0) {
    rows.push(h('div', {class: 'profile-detail'}, [
      h('span', language.text('Data used')),
      h('span', formatBytes(used, 1, false) + ' / ' + formatBytes(total, 1, false))
    ]));
    rows.push(h('div', {class: 'profile-meter', attrs: {'aria-hidden': 'true'}}, [
      h('div', {style: {width: Math.min(100, 100 * used / total) + '%'}})
    ]));
  }
  const seconds = Number(info.expire);
  if (Number.isSafeInteger(seconds) && seconds > 0) {
    const end = moment.unix(seconds);
    if (end.isValid()) {
      const elapsed = end.isSameOrBefore(now);
      rows.push(h('div', {class: ['profile-detail', {'profile-expired': elapsed}]}, [
        h('span', language.text(elapsed ? 'Expired' : 'Expires')),
        h('time', {attrs: {datetime: end.toISOString(), title: end.format('YYYY-MM-DD HH:mm:ss Z')}},
          end.format('YYYY-MM-DD HH:mm:ss'))
      ]));
    }
  }
  return rows.length ? h('div', {class: 'profile-details'}, rows) : null;
};
