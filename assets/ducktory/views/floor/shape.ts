import type { TreeBranch, TreeLevel, TreeNode } from '../../design-system'
import { patch } from '../shared/links'

export interface ShapeStation {
  id: string
  label: string
  href: string
}

export interface ShapeGroup {
  id: string
  name: string
  root: ShapeStation | null
  sends: ShapeBranch[]
  loose: ShapeBranch[]
}

export type ShapeBranch = { id: string; station: ShapeStation } | { id: string; group: ShapeGroup }

export function toTree(shape: ShapeGroup, openStationId: string | null): TreeLevel {
  const node = (station: ShapeStation): TreeNode => ({
    id: `floor-shape-station-${station.id}`,
    label: station.label,
    link: patch(station.href, openStationId ? 'replace' : 'push'),
    current: station.id === openStationId,
  })

  const branch = (entry: ShapeBranch): TreeBranch =>
    'station' in entry
      ? { id: entry.id, node: node(entry.station) }
      : {
          id: entry.id,
          group: { ...level(entry.group), id: `floor-shape-group-${entry.group.id}`, label: entry.group.name },
        }

  const level = (group: ShapeGroup): TreeLevel => ({
    root: group.root && node(group.root),
    branchesLabel: group.root ? `${group.root.label} sends to` : undefined,
    branches: group.sends.map(branch),
    loose: group.loose.map(branch),
  })

  return level(shape)
}
