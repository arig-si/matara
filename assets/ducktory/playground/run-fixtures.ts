import type { GanttLane, GanttTask } from '../design-system'

interface RunItem {
  title: string
  station: string
  created: string
  accepted?: string
  turns: [start: string, end?: string][]
  sent?: RunItem[]
}

const at = (clock: string) => `2026-12-24T${clock}`

const lane = (item: RunItem): GanttLane => ({
  id: item.title,
  name: item.title,
  detail: item.station,
  rows: item.sent?.map(lane),
})

const bars = (item: RunItem, now = ''): GanttTask[] => [
  {
    id: item.title,
    laneId: item.title,
    name: item.title,
    start: at(item.created),
    end: at(item.accepted ?? now),
    status: item.accepted ? 'done' : 'doing',
    segments: item.turns.map(([start, end = now]) => ({ kind: 'working', start: at(start), end: at(end) })),
  },
  ...(item.sent ?? []).flatMap((sent) => bars(sent, now)),
]

const threePostcards: RunItem = {
  title: 'Three postcards, in English and in French',
  station: 'Editor',
  created: '17:56:53.606',
  accepted: '17:58:59.807',
  turns: [
    ['17:56:56.106', '17:57:06.637'],
    ['17:57:10.390', '17:57:15.823'],
    ['17:57:15.827', '17:57:23.919'],
    ['17:57:23.923', '17:57:31.295'],
    ['17:57:31.299', '17:57:36.647'],
    ['17:57:36.649', '17:57:43.656'],
    ['17:57:43.660', '17:57:46.556'],
    ['17:57:46.558', '17:57:52.716'],
    ['17:57:52.719', '17:57:55.966'],
    ['17:57:57.962', '17:58:13.294'],
    ['17:58:18.455', '17:58:21.093'],
    ['17:58:39.818', '17:58:51.990'],
  ],
  sent: [
    {
      title: 'Postcard from Lisbon',
      station: 'Writer',
      created: '17:57:05.372',
      accepted: '17:57:42.672',
      turns: [['17:57:06.860', '17:57:14.265']],
    },
    {
      title: 'Postcard from Kyoto',
      station: 'Writer',
      created: '17:57:05.448',
      accepted: '17:58:03.728',
      turns: [['17:57:06.646', '17:57:13.253'], ['17:57:30.347', '17:57:35.448']],
    },
    {
      title: 'Postcard',
      station: 'Writer',
      created: '17:57:05.515',
      accepted: '17:57:51.767',
      turns: [['17:57:07.883', '17:57:18.002'], ['17:57:22.947', '17:57:28.119']],
    },
    {
      title: 'Review Kyoto postcard',
      station: 'Critic',
      created: '17:57:14.920',
      accepted: '17:57:30.365',
      turns: [['17:57:16.311', '17:57:26.651']],
    },
    {
      title: 'Review Lisbon postcard',
      station: 'Critic',
      created: '17:57:23.012',
      accepted: '17:57:42.638',
      turns: [['17:57:25.418', '17:57:38.982']],
    },
    {
      title: 'Review Oslo postcard',
      station: 'Critic',
      created: '17:57:35.805',
      accepted: '17:57:51.739',
      turns: [['17:57:37.050', '17:57:47.190']],
    },
    {
      title: 'Review reworked Kyoto postcard',
      station: 'Critic',
      created: '17:57:42.708',
      accepted: '17:58:03.697',
      turns: [['17:57:43.859', '17:57:59.740']],
    },
    {
      title: 'translate all three',
      station: 'Translation lead',
      created: '17:58:12.442',
      accepted: '17:58:49.593',
      turns: [['17:58:15.061', '17:58:24.887'], ['17:58:28.618', '17:58:30.978'], ['17:58:30.982', '17:58:41.156']],
      sent: [
        {
          title: 'Translate Lisbon postcard into French',
          station: 'Translator',
          created: '17:58:23.978',
          accepted: '17:58:36.042',
          turns: [['17:58:25.181', '17:58:31.656']],
        },
        {
          title: 'Translate Kyoto postcard into French',
          station: 'Translator',
          created: '17:58:24.014',
          accepted: '17:58:36.075',
          turns: [['17:58:25.317', '17:58:31.319']],
        },
        {
          title: 'Translate Oslo postcard into French',
          station: 'Translator',
          created: '17:58:24.049',
          accepted: '17:58:36.108',
          turns: [['17:58:25.317', '17:58:33.513']],
        },
      ],
    },
  ],
}

const sixPostcards: RunItem = {
  title: 'Six postcards, each reviewed',
  station: 'Editor',
  created: '18:14:10.827',
  turns: [
    ['18:14:12.183', '18:14:24.523'],
    ['18:14:27.856', '18:14:30.376'],
    ['18:14:30.379', '18:14:42.368'],
    ['18:14:46.655', '18:14:50.262'],
    ['18:14:50.268'],
  ],
  sent: [
    {
      title: 'Postcard from Lisbon',
      station: 'Writer',
      created: '18:14:22.933',
      turns: [['18:14:24.247', '18:14:32.137']],
    },
    {
      title: 'Postcard from Kyoto',
      station: 'Writer',
      created: '18:14:23.003',
      turns: [['18:14:24.402', '18:14:31.533']],
    },
    {
      title: 'Postcard from Oslo',
      station: 'Writer',
      created: '18:14:23.069',
      turns: [['18:14:24.615', '18:14:30.862']],
    },
    {
      title: 'Postcard from Lima',
      station: 'Writer',
      created: '18:14:23.100',
      turns: [['18:14:24.426', '18:14:31.194']],
    },
    {
      title: 'Postcard from Cairo',
      station: 'Writer',
      created: '18:14:23.140',
      turns: [['18:14:24.410', '18:14:32.111']],
    },
    {
      title: 'Postcard from Hanoi',
      station: 'Writer',
      created: '18:14:23.211',
      turns: [['18:14:25.831', '18:14:33.401']],
    },
    {
      title: 'Review postcard from Lisbon',
      station: 'Critic',
      created: '18:14:41.144',
      turns: [['18:14:42.440']],
    },
    {
      title: 'Review postcard from Kyoto',
      station: 'Critic',
      created: '18:14:41.180',
      turns: [['18:14:42.717']],
    },
    {
      title: 'Review postcard from Oslo',
      station: 'Critic',
      created: '18:14:41.260',
      turns: [['18:14:43.750']],
    },
    {
      title: 'Review postcard from Lima',
      station: 'Critic',
      created: '18:14:41.286',
      turns: [['18:14:43.887']],
    },
    {
      title: 'Review postcard from Cairo',
      station: 'Critic',
      created: '18:14:41.328',
      turns: [['18:14:43.987']],
    },
    {
      title: 'Review postcard from Hanoi',
      station: 'Critic',
      created: '18:14:41.363',
      turns: [],
    },
  ],
}

export const endedLanes = [lane(threePostcards)]
export const endedTasks = bars(threePostcards)

const stoppedAt = '18:14:50.827'

export const runningNow = at(stoppedAt)
export const runningLanes = [lane(sixPostcards)]
export const runningTasks = bars(sixPostcards, stoppedAt)
