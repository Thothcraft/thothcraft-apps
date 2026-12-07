import { omiApi } from './apiClient'
import { mapGraphResponse, mapRebuildResponse } from './knowledgeGraphMap'
import type { KnowledgeGraph, RebuildResult } from '../../../shared/types'
import type { KnowledgeGraphResponse } from './omiApi.generated'

export async function fetchKnowledgeGraph(): Promise<KnowledgeGraph> {
  // Edge profile: the brain serves the semantic map at /v1/context/map —
  // entities grouped by kind + active relationships — and has no
  // /v1/knowledge-graph. Map it onto the same KnowledgeGraph shape.
  if (import.meta.env.VITE_THOTHCRAFT_EDGE === '1') {
    const r = await omiApi.get<ContextMapResponse>('/v1/context/map')
    return mapContextMap(r.data)
  }
  const r = await omiApi.get<KnowledgeGraphResponse>('/v1/knowledge-graph')
  return mapGraphResponse(r.data)
}

type ContextMapEntity = {
  id: string
  kind: string
  name: string
  aliases?: string[]
}
type ContextMapRel = {
  subject: string
  predicate: string
  object: string
}
type ContextMapResponse = {
  relationships?: ContextMapRel[]
} & Record<string, ContextMapEntity[] | ContextMapRel[] | object>

function mapContextMap(raw: ContextMapResponse): KnowledgeGraph {
  const nodes: KnowledgeGraph['nodes'] = []
  for (const [group, items] of Object.entries(raw)) {
    if (group === 'relationships' || group === 'states' || group === 'builder' || !Array.isArray(items)) {
      continue
    }
    for (const e of items as ContextMapEntity[]) {
      nodes.push({ id: e.id, label: e.name ?? e.id, nodeType: e.kind ?? 'concept', aliases: e.aliases ?? [], memoryIds: [] })
    }
  }
  const edges: KnowledgeGraph['edges'] = (raw.relationships ?? [])
    .filter((r) => r.subject !== r.object)
    .map((r) => ({
      id: `rel:${r.subject}:${r.predicate}:${r.object}`,
      sourceId: r.subject,
      targetId: r.object,
      label: r.predicate,
      memoryIds: []
    }))
  return { nodes, edges }
}

// Server-side background rebuild from up to 500 memories. Rate-limited.
export async function rebuildKnowledgeGraph(): Promise<RebuildResult> {
  const r = await omiApi.post('/v1/knowledge-graph/rebuild')
  return mapRebuildResponse(r.data)
}

// Exported for a later milestone (delete-graph UI); intentionally unused in Milestone A.
export async function deleteKnowledgeGraph(): Promise<void> {
  await omiApi.delete('/v1/knowledge-graph')
}
