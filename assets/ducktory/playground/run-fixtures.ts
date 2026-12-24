import type { GanttLane, GanttTask } from '../design-system'

interface RunItem {
  title: string
  station: string
  created: string
  accepted: string
  turns: [start: string, end: string][]
  sent?: RunItem[]
}

const at = (clock: string) => `2026-12-24T${clock}`

const lane = (item: RunItem): GanttLane => ({
  id: item.title,
  name: item.title,
  detail: item.station,
  rows: item.sent?.map(lane),
})

function bar(item: RunItem, now: string): GanttTask {
  const base = { id: item.title, laneId: item.title, name: item.title, start: at(item.created) }
  if (item.created > now) return { ...base, end: at(item.accepted), status: 'todo', segments: [] }

  const open = item.accepted > now
  const end = open ? now : item.accepted
  return {
    ...base,
    end: at(end),
    status: open ? 'doing' : 'done',
    segments: item.turns
      .filter(([start]) => start < end)
      .map(([start, stop]) => ({ kind: 'working', start: at(start), end: at(stop < end ? stop : end) })),
  }
}

const bars = (item: RunItem, now: string): GanttTask[] => [
  bar(item, now),
  ...(item.sent ?? []).flatMap((sent) => bars(sent, now)),
]

const run = (item: RunItem, now: string) => ({ lanes: [lane(item)], tasks: bars(item, now), now: at(now) })

const threePostcards: RunItem = {
  title: 'Three postcards, in English and in French',
  station: 'Editor',
  created: '09:00:00',
  accepted: '11:06:12',
  turns: [
    ['09:02:30', '09:13:01'],
    ['09:16:47', '09:22:13'],
    ['09:22:13', '09:30:18'],
    ['09:30:19', '09:37:41'],
    ['09:37:41', '09:43:02'],
    ['09:43:02', '09:50:03'],
    ['09:50:03', '09:52:56'],
    ['09:52:57', '09:59:06'],
    ['09:59:06', '10:02:21'],
    ['10:04:21', '10:19:41'],
    ['10:24:50', '10:27:29'],
    ['10:46:12', '10:58:23'],
  ],
  sent: [
    {
      title: 'Postcard from Lisbon',
      station: 'Writer',
      created: '09:11:45',
      accepted: '09:49:03',
      turns: [['09:13:15', '09:20:39']],
    },
    {
      title: 'Postcard from Kyoto',
      station: 'Writer',
      created: '09:11:50',
      accepted: '10:10:07',
      turns: [['09:13:02', '09:19:38'], ['09:36:44', '09:41:50']],
    },
    {
      title: 'Postcard',
      station: 'Writer',
      created: '09:11:54',
      accepted: '09:58:09',
      turns: [['09:14:16', '09:24:23'], ['09:29:20', '09:34:30']],
    },
    {
      title: 'Review Kyoto postcard',
      station: 'Critic',
      created: '09:21:18',
      accepted: '09:36:45',
      turns: [['09:22:42', '09:33:02']],
    },
    {
      title: 'Review Lisbon postcard',
      station: 'Critic',
      created: '09:29:24',
      accepted: '09:49:01',
      turns: [['09:31:48', '09:45:22']],
    },
    {
      title: 'Review Oslo postcard',
      station: 'Critic',
      created: '09:42:11',
      accepted: '09:58:07',
      turns: [['09:43:26', '09:53:35']],
    },
    {
      title: 'Review reworked Kyoto postcard',
      station: 'Critic',
      created: '09:49:06',
      accepted: '10:10:05',
      turns: [['09:50:15', '10:06:08']],
    },
    {
      title: 'translate all three',
      station: 'Translation lead',
      created: '10:18:50',
      accepted: '10:55:59',
      turns: [['10:21:27', '10:31:16'], ['10:35:00', '10:37:22'], ['10:37:22', '10:47:33']],
      sent: [
        {
          title: 'Translate Lisbon postcard into French',
          station: 'Translator',
          created: '10:30:22',
          accepted: '10:42:26',
          turns: [['10:31:34', '10:38:03']],
        },
        {
          title: 'Translate Kyoto postcard into French',
          station: 'Translator',
          created: '10:30:24',
          accepted: '10:42:28',
          turns: [['10:31:42', '10:37:42']],
        },
        {
          title: 'Translate Oslo postcard into French',
          station: 'Translator',
          created: '10:30:26',
          accepted: '10:42:30',
          turns: [['10:31:42', '10:39:54']],
        },
      ],
    },
  ],
}

const sixPostcards: RunItem = {
  title: 'Six postcards, each reviewed',
  station: 'Editor',
  created: '09:00:00',
  accepted: '10:41:50',
  turns: [
    ['09:01:21', '09:13:41'],
    ['09:17:01', '09:19:32'],
    ['09:19:33', '09:31:32'],
    ['09:35:49', '09:39:26'],
    ['09:39:26', '09:48:20'],
    ['09:48:20', '10:09:19'],
    ['10:09:19', '10:24:04'],
  ],
  sent: [
    {
      title: 'Postcard from Lisbon',
      station: 'Writer',
      created: '09:12:06',
      accepted: '09:58:12',
      turns: [['09:13:25', '09:21:18']],
    },
    {
      title: 'Postcard from Kyoto',
      station: 'Writer',
      created: '09:12:10',
      accepted: '09:47:13',
      turns: [['09:13:34', '09:20:42']],
    },
    {
      title: 'Postcard from Oslo',
      station: 'Writer',
      created: '09:12:14',
      accepted: '10:02:56',
      turns: [['09:13:47', '09:20:02']],
    },
    {
      title: 'Postcard from Lima',
      station: 'Writer',
      created: '09:12:16',
      accepted: '10:08:17',
      turns: [['09:13:35', '09:20:21']],
    },
    {
      title: 'Postcard from Cairo',
      station: 'Writer',
      created: '09:12:18',
      accepted: '10:05:45',
      turns: [['09:13:34', '09:21:17']],
    },
    {
      title: 'Postcard from Hanoi',
      station: 'Writer',
      created: '09:12:22',
      accepted: '10:15:36',
      turns: [['09:15:00', '09:22:34']],
    },
    {
      title: 'Review postcard from Lisbon',
      station: 'Critic',
      created: '09:30:18',
      accepted: '09:52:37',
      turns: [['09:31:36', '09:42:22']],
    },
    {
      title: 'Review postcard from Kyoto',
      station: 'Critic',
      created: '09:30:21',
      accepted: '09:44:56',
      turns: [['09:31:53', '09:40:44']],
    },
    {
      title: 'Review postcard from Oslo',
      station: 'Critic',
      created: '09:30:25',
      accepted: '09:58:13',
      turns: [['09:32:55', '09:42:11']],
    },
    {
      title: 'Review postcard from Lima',
      station: 'Critic',
      created: '09:30:27',
      accepted: '10:05:47',
      turns: [['09:33:03', '09:43:42']],
    },
    {
      title: 'Review postcard from Cairo',
      station: 'Critic',
      created: '09:30:30',
      accepted: '10:02:57',
      turns: [['09:33:09', '09:42:42']],
    },
    {
      title: 'Review postcard from Hanoi',
      station: 'Critic',
      created: '09:30:32',
      accepted: '10:13:56',
      turns: [['09:46:10', '09:58:00']],
    },
  ],
}

export const threePostcardsRun = run(threePostcards, '10:00:00')
export const sixPostcardsRun = run(sixPostcards, '09:40:00')
