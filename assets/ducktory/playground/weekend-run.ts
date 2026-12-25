import type { GanttBar, GanttPart, GanttWorker } from '../design-system'

interface WorkItem {
  id: string
  title: string
  station: string
  created: string
  ended: string
  turns: [start: string, end: string][]
  parts?: WorkPart[]
}

interface WorkPart {
  id: string
  title: string
  started: string
  ended: string
  after?: string[]
  sent?: WorkItem[]
}

const weekend: WorkItem = {
  id: '2124a6',
  title: 'A weekend in three cities',
  station: 'Editor',
  created: '08:59:20.824672',
  ended: '09:22:16.801835',
  turns: [
    ['08:59:22.131862', '08:59:32.167464'],
    ['09:00:35.894463', '09:00:44.003896'],
    ['09:01:04.630533', '09:01:07.586255'],
    ['09:01:07.597168', '09:01:33.393021'],
    ['09:01:33.40249', '09:01:45.307484'],
    ['09:01:45.315', '09:01:48.227561'],
    ['09:02:05.2792', '09:02:13.090176'],
    ['09:02:13.096901', '09:02:34.379182'],
    ['09:02:37.549398', '09:02:43.832029'],
    ['09:02:43.837745', '09:02:49.645661'],
    ['09:03:10.94043', '09:03:16.910633'],
    ['09:03:16.916797', '09:03:19.360925'],
    ['09:03:34.996312', '09:04:00.153284'],
    ['09:04:00.15987', '09:04:02.556096'],
    ['09:04:03.543892', '09:04:09.582715'],
    ['09:04:29.465417', '09:04:35.694892'],
    ['09:04:59.857285', '09:05:02.201978'],
    ['09:05:19.11873', '09:06:06.247034'],
    ['09:06:31.454184', '09:06:34.831218'],
    ['09:06:37.505191', '09:06:39.803113'],
    ['09:06:59.055123', '09:07:05.877626'],
    ['09:07:08.700315', '09:07:14.384962'],
    ['09:07:28.057718', '09:07:30.618252'],
    ['09:07:32.825359', '09:07:57.410015'],
    ['09:08:01.542678', '09:08:04.007514'],
    ['09:08:05.003657', '09:08:10.013175'],
    ['09:09:12.837872', '09:09:18.201981'],
    ['09:11:45.028797', '09:12:51.34731'],
  ],
  parts: [
    {
      id: 'e08b5e',
      title: 'Agree the outline with the customer',
      started: '08:59:31',
      ended: '09:00:42',
    },
    {
      id: '778346',
      title: 'Lisbon chapter',
      started: '09:00:42',
      ended: '09:03:40',
      after: ['e08b5e'],
      sent: [
        {
          id: '51f3fe',
          title: 'Facts for Lisbon',
          station: 'Researcher',
          created: '09:00:42.9373',
          ended: '09:01:43.965768',
          turns: [
            ['09:00:45.665523', '09:01:35.191799'],
          ],
        },
        {
          id: 'f36965',
          title: 'Write the Lisbon chapter',
          station: 'Writer',
          created: '09:01:44.066744',
          ended: '09:03:40.910825',
          turns: [
            ['09:01:45.307082', '09:02:38.868697'],
          ],
        },
        {
          id: '9ce35d',
          title: 'Review the Lisbon chapter',
          station: 'Critic',
          created: '09:02:43.067183',
          ended: '09:03:40.877901',
          turns: [
            ['09:02:45.477235', '09:03:36.608617'],
          ],
        },
      ],
    },
    {
      id: 'aaa158',
      title: 'Kyoto chapter',
      started: '09:00:42',
      ended: '09:05:24',
      after: ['e08b5e'],
      sent: [
        {
          id: 'a8f3cf',
          title: 'Facts for Kyoto',
          station: 'Researcher',
          created: '09:00:43.022711',
          ended: '09:01:43.914734',
          turns: [
            ['09:00:44.646893', '09:01:34.961684'],
          ],
        },
        {
          id: '19a305',
          title: 'Write the Kyoto chapter',
          station: 'Writer',
          created: '09:01:44.017721',
          ended: '09:05:24.144312',
          turns: [
            ['09:01:45.202575', '09:02:43.798706'],
            ['09:03:59.011301', '09:04:30.984425'],
          ],
        },
        {
          id: 'e277b7',
          title: 'Review the Kyoto chapter',
          station: 'Critic',
          created: '09:02:48.954748',
          ended: '09:22:16.801835',
          turns: [
            ['09:02:51.499234', '09:03:37.08964'],
          ],
        },
        {
          id: 'c1e77c',
          title: 'Review the Kyoto chapter (reworked)',
          station: 'Critic',
          created: '09:04:34.767351',
          ended: '09:05:24.109949',
          turns: [
            ['09:04:37.28868', '09:05:20.545368'],
          ],
        },
      ],
    },
    {
      id: '403dc3',
      title: 'Oslo chapter',
      started: '09:00:42',
      ended: '09:04:08',
      after: ['e08b5e'],
      sent: [
        {
          id: '24f6ef',
          title: 'Facts for Oslo',
          station: 'Researcher',
          created: '09:00:43.071916',
          ended: '09:02:12.166576',
          turns: [
            ['09:00:45.488009', '09:01:10.523405'],
            ['09:01:32.648514', '09:02:07.060929'],
          ],
        },
        {
          id: '02622a',
          title: 'Write the Oslo chapter',
          station: 'Writer',
          created: '09:02:12.221599',
          ended: '09:04:08.464285',
          turns: [
            ['09:02:13.388232', '09:03:12.188863'],
          ],
        },
        {
          id: '8bbe30',
          title: 'Review the Oslo chapter',
          station: 'Critic',
          created: '09:03:16.212462',
          ended: '09:04:08.43429',
          turns: [
            ['09:03:17.494464', '09:04:04.883845'],
          ],
        },
      ],
    },
    {
      id: '0224e7',
      title: 'Fact check',
      started: '09:06:05',
      ended: '09:07:13',
      after: ['778346', 'aaa158', '403dc3'],
      sent: [
        {
          id: '17c4b3',
          title: 'Check the facts of the three chapters',
          station: 'Fact checker',
          created: '09:06:05.180981',
          ended: '09:07:13.564522',
          turns: [
            ['09:06:07.6118', '09:07:10.893576'],
          ],
        },
      ],
    },
    {
      id: '091c01',
      title: 'Introduction',
      started: '09:06:05',
      ended: '09:07:37',
      after: ['778346', 'aaa158', '403dc3'],
      sent: [
        {
          id: 'd23a31',
          title: 'Write the introduction',
          station: 'Writer',
          created: '09:06:05.218802',
          ended: '09:07:37.248437',
          turns: [
            ['09:06:06.527635', '09:06:59.885797'],
          ],
        },
        {
          id: 'f01426',
          title: 'Review the introduction',
          station: 'Critic',
          created: '09:07:05.12382',
          ended: '09:07:37.21583',
          turns: [
            ['09:07:07.67048', '09:07:37.223254'],
          ],
        },
      ],
    },
    {
      id: '0b7117',
      title: 'French edition',
      started: '09:07:56',
      ended: '09:11:49',
      after: ['091c01'],
      sent: [
        {
          id: 'd0fe2a',
          title: 'French edition',
          station: 'Translation lead',
          created: '09:07:56.541838',
          ended: '09:11:49.319584',
          turns: [
            ['09:07:59.100132', '09:08:05.828338'],
            ['09:09:17.380592', '09:09:23.225552'],
            ['09:09:30.01442', '09:09:32.467813'],
            ['09:09:49.306363', '09:10:18.428186'],
            ['09:10:40.472861', '09:10:42.881468'],
            ['09:11:01.948428', '09:11:07.889881'],
            ['09:11:07.897123', '09:11:47.616403'],
          ],
          parts: [
            {
              id: '59205b',
              title: 'French word list',
                      started: '09:09:22',
              ended: '09:09:53',
              sent: [
                {
                  id: 'b23020',
                  title: 'French word list',
                  station: 'Translator',
                  created: '09:09:22.356224',
                  ended: '09:09:53.430101',
                  turns: [
                    ['09:09:23.881764', '09:09:50.92578'],
                  ],
                },
              ],
            },
            {
              id: 'a61098',
              title: 'Translate Introduction',
                      started: '09:10:17',
              ended: '09:11:06',
              after: ['59205b'],
              sent: [
                {
                  id: '9bb893',
                  title: 'Translate Introduction',
                  station: 'Translator',
                  created: '09:10:17.177048',
                  ended: '09:11:06.886623',
                  turns: [
                    ['09:10:19.903837', '09:11:04.239424'],
                  ],
                },
              ],
            },
            {
              id: '45e6f7',
              title: 'Translate Lisbon chapter',
                      started: '09:10:17',
              ended: '09:11:12',
              after: ['59205b'],
              sent: [
                {
                  id: '33c53a',
                  title: 'Translate Lisbon chapter',
                  station: 'Translator',
                  created: '09:10:17.22871',
                  ended: '09:11:12.867333',
                  turns: [
                    ['09:10:19.772815', '09:11:06.003075'],
                  ],
                },
              ],
            },
            {
              id: '9ab2a3',
              title: 'Translate Kyoto chapter',
                      started: '09:10:17',
              ended: '09:11:06',
              after: ['59205b'],
              sent: [
                {
                  id: 'bdc4c3',
                  title: 'Translate Kyoto chapter',
                  station: 'Translator',
                  created: '09:10:17.282387',
                  ended: '09:11:06.918566',
                  turns: [
                    ['09:10:18.916973', '09:11:03.892377'],
                  ],
                },
              ],
            },
            {
              id: 'd4ca08',
              title: 'Translate Oslo chapter',
                      started: '09:10:17',
              ended: '09:11:12',
              after: ['59205b'],
              sent: [
                {
                  id: '2dd08a',
                  title: 'Translate Oslo chapter',
                  station: 'Translator',
                  created: '09:10:17.363011',
                  ended: '09:11:12.82558',
                  turns: [
                    ['09:10:18.611215', '09:11:05.333721'],
                  ],
                },
              ],
            },
            {
              id: 'df633c',
              title: 'Read the French edition through',
                      started: '09:11:12',
              ended: '09:11:44',
              after: ['a61098', '45e6f7', '9ab2a3', 'd4ca08'],
            },
          ],
        },
      ],
    },
    {
      id: '527b59',
      title: 'Assemble the booklet',
      started: '09:11:49',
      ended: '09:12:46',
      after: ['0224e7', '0b7117'],
    },
  ],
}

const ENDED = weekend.ended
const at = (clock: string) => `2026-12-25T${clock}`

function barAt(item: WorkItem, now: string): GanttBar {
  const end = item.ended <= now ? item.ended : now
  return {
    id: item.id,
    name: item.title,
    start: at(item.created),
    end: item.ended <= now ? at(item.ended) : undefined,
    working: item.turns
      .filter(([start]) => start < end)
      .map(([start, stop]) => ({ start: at(start), end: at(stop < end ? stop : end) })),
  }
}

function workersAt({ id, sent = [] }: WorkPart, now: string): GanttWorker[] {
  const created = sent.filter((item) => item.created <= now)
  return [...new Set(created.map((item) => item.station))].map((station) => {
    const items = created.filter((item) => item.station === station)
    return {
      id: `${id}/${station}`,
      name: station,
      bars: items.map((item) => barAt(item, now)),
      parts: items.flatMap((item) => partsAt(item, now)),
    }
  })
}

const partsAt = ({ parts = [] }: WorkItem, now: string): GanttPart[] =>
  parts.map((part) => {
    const shared = { id: part.id, title: part.title, after: part.after, workers: workersAt(part, now) }
    if (part.started > now) return { ...shared, state: 'planned' }
    if (part.ended > now) return { ...shared, state: 'started', start: at(part.started) }
    return { ...shared, state: 'done', start: at(part.started), end: at(part.ended) }
  })

const weekendAt = (now: string) => ({
  workers: [{ id: 'editor', name: weekend.station, bars: [barAt(weekend, now)], parts: partsAt(weekend, now) }],
  now: now < ENDED ? at(now) : undefined,
})

export const weekendInRework = weekendAt('09:04:50')
export const weekendInFrench = weekendAt('09:10:45')
export const weekendEnded = weekendAt(ENDED)
