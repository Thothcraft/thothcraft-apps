# 05 · Class diagrams

## 1. Domain model (Room1 database)

```mermaid
classDiagram
  direction LR
  class Account {
    +uid: str
    +email: str
    +role: owner|member
    +scopes: set
  }
  class Person {
    +person_id
    +display_name
    +account_uid?
    +speech_profile_id?
  }
  class Device {
    <<abstract>>
    +device_id  +kind  +model  +firmware  +transport
    +last_seen  +battery?  +status
  }
  class Room1Device {
    +room_id
    +tls_fp
    +pubkey
    +ap_ssid
  }
  class Necklace {
    +codec
    +imu_odr_hz
    +storage_bytes
  }
  class Watch {
    +imu_odr_hz
    +worn?
  }
  class Earbuds {
    +side
    +caps
  }
  class Esp32Node {
    +side: L|R
    +channel
    +csi_rate_hz
  }
  class ClientDevice {
    +platform: android|ios|macos|windows|linux|web
    +relay_pubkey
  }
  class DeviceAssociation {
    +device_id
    +person_id?
    +room_id?
    +valid_from
    +valid_to?
  }
  class Place {
    +place_id
    +name
    +lat
    +lon
    +radius_m
    +kind: home|work|custom
  }
  class Room {
    +room_id
    +place_id
    +name
    +dims
    +room_doc_rev
  }
  class Room1Pose {
    +pos
    +yaw_deg
    +esp_l_pos
    +esp_r_pos
    +confirmed
  }
  class Zone {
    +zone_id
    +code: L_NEAR..R_FAR
    +label
    +activity_hint?
  }
  class Calibration {
    +cal_id
    +room_id
    +r_th_m
    +model_version
    +metrics
    +status: provisional|active|retired
  }
  class Session {
    +session_id
    +mode: audio|training
    +state
    +started_at
    +stopped_at
    +bundle_path
  }
  class Participant {
    +device_id
    +acked_at
    +clock_offset_ms
    +coverage
    +status
  }
  class Stream {
    +stream_id
    +device_id
    +schema
    +rate_hz
    +units
  }
  class Label {
    +label_id
    +session_id?
    +t0
    +t1
    +track
    +value
    +author
    +rev
  }
  class Observation {
    +obs_id
    +schema
    +subject
    +value
    +confidence
    +t
    +valid_until
    +model_version
    +evidence[]
  }
  class ModelVersion {
    +model_id
    +task: presence|zone|har|posture
    +version
    +artifact
    +evaluation_id
    +active
  }
  class Evaluation {
    +evaluation_id
    +dataset_manifest
    +split
    +metrics
    +created_at
  }
  class Conversation {
    +id
    +source
    +started_at
    +finished_at
    +title
    +overview
    +session_id?
  }
  class TranscriptSegment {
    +text
    +speaker
    +start
    +end
    +person_id?
  }
  class Memory {
    +id
    +content
    +category
    +visibility
  }
  class ActionItem {
    +id
    +description
    +due_at?
    +completed
    +task_id?
  }
  class Task {
    +task_id
    +title
    +folder
    +template
    +status
    +route: local|codex
  }
  class TaskRun {
    +run_id
    +started_at
    +ended_at
    +exit
    +log_path
    +outputs[]
  }
  class Note {
    +path
    +title
    +tags
    +updated_at
    +etag
  }
  class NoteLink {
    +src_path
    +dst_path
    +kind: wikilink|embed
  }
  class CalendarEvent {
    +event_id
    +provider
    +calendar_id
    +start
    +end
    +title
    +etag
  }
  class Reminder {
    +reminder_id
    +due_at
    +target: phone|watch
    +state
  }
  class Integration {
    +provider: gdrive|onedrive|gcal|m365
    +account
    +scopes
    +status
  }
  class TimelineItem {
    +item_id
    +track
    +t0
    +t1
    +kind: observation|label|event
    +ref
  }
  Device <|-- Room1Device
  Device <|-- Necklace
  Device <|-- Watch
  Device <|-- Earbuds
  Device <|-- Esp32Node
  Device <|-- ClientDevice
  Account "1" --> "*" Device : owns
  Account "1" --> "*" Person
  Device "1" --> "*" DeviceAssociation
  DeviceAssociation --> Person
  DeviceAssociation --> Room
  Place "1" --> "*" Room
  Room "1" --> "1" Room1Pose
  Room "1" --> "6" Zone
  Room "1" --> "*" Calibration
  Session "1" --> "*" Participant
  Session "1" --> "*" Stream
  Session "1" --> "*" Label
  Stream --> Device
  Observation --> ModelVersion
  ModelVersion --> Evaluation
  Calibration --> ModelVersion
  Conversation "1" --> "*" TranscriptSegment
  Conversation "1" --> "*" ActionItem
  Conversation --> Note : generates
  ActionItem --> Task : promoted to
  Task "1" --> "*" TaskRun
  Note "1" --> "*" NoteLink
  CalendarEvent "1" --> "*" Reminder
  TimelineItem ..> Observation
  TimelineItem ..> Label
  TimelineItem ..> Conversation
  TimelineItem ..> CalendarEvent
  TimelineItem ..> TaskRun
```

## 2. Room1 service layer

```mermaid
classDiagram
  direction TB
  class ApiGateway {
    +authenticate(req) Principal
    +authorize(principal, scope)
    +route(req)
  }
  class Principal {
    +uid
    +kind: user|device|member
    +scopes
  }
  class FirebaseVerifier {
    +verify(id_token) Claims
    -jwks_cache
  }
  class DeviceTokenService {
    +issue(device_id, scopes)
    +verify(token)
  }
  class ListenService {
    +open_session(codec, lang) ListenSession
    +finalize(conv_id)
  }
  class ListenSession {
    +push(frame)
    +segments() AsyncIter
    +close()
  }
  class SttEngine {
    <<interface>> +transcribe_stream(pcm) +transcribe_file(path)
  }
  class WhisperEngine {
    +model: base|small
    +compute: int8
  }
  class VadGate {
    +is_speech(frame) bool
  }
  class ChatService {
    +send(messages, ctx) AsyncIter~Token~
  }
  class LlmClient {
    <<interface>> +complete(prompt, tools)
  }
  class LlamaCppClient {
    +endpoint
    +model
  }
  class OpenAiClient {
    +model
    +api_key_ref
  }
  class AgentRouter {
    +route(request, ctx) Route
    -rules
    -classifier
  }
  class ToolRegistry {
    +register(Tool)
    +call(name, args, principal)
  }
  class Tool {
    <<interface>> +name
    +schema
    +risk: low|confirm|deny
    +run()
  }
  class TaskService {
    +create(spec) Task
    +run(task_id) TaskRun
    +rerun()
    +cancel()
  }
  class CodexBackend {
    +exec(folder, prompt, sandbox) RunResult
  }
  class LocalAgentBackend {
    +exec(folder, plan) RunResult
  }
  class Sandbox {
    +bind_rw(path)
    +bind_ro(path)
    +egress(allow)
    +spawn(cmd)
  }
  class TtsService {
    +synthesize(text, voice) Audio
  }
  class PiperEngine {
    +voice
    +sample_rate
  }
  class ConversationPipeline {
    +on_finished(conv)
    -summarize
    -extract_memories
    -extract_action_items
    -write_note
  }
  class RetrievalService {
    +search(query, filters) Hits
    -fts
    -vectors
  }
  class Embedder {
    +embed(texts) ndarray
  }
  class TimelineService {
    +query(from,to,tracks) Items
    +subscribe(tracks) Stream
    +correct(item, label)
  }
  class SessionService {
    +prepare(spec)
    +start()
    +stop()
    +manifest()
  }
  class StreamIngest {
    +ingest(batch)
    -outbox_dedup
    -clock_map
  }
  class NotesService {
    +write(path, md)
    +links(path)
    +backlinks(path)
    +reindex()
  }
  class DriveService {
    +mount(provider)
    +bisync(path)
    +status()
  }
  class CalendarService {
    +sync()
    +create(event)
    +update()
    +delete()
  }
  class RelayService {
    +listen()
    +reply(msg)
    +put_chunk()
    +get_chunk()
  }
  class SecretStore {
    +put(name, value)
    +get(name)
  }
  ApiGateway --> FirebaseVerifier
  ApiGateway --> DeviceTokenService
  ApiGateway --> Principal
  ListenService --> SttEngine
  ListenService --> VadGate
  SttEngine <|.. WhisperEngine
  ChatService --> AgentRouter
  ChatService --> RetrievalService
  AgentRouter --> LlmClient
  LlmClient <|.. LlamaCppClient
  LlmClient <|.. OpenAiClient
  AgentRouter --> TaskService
  ChatService --> ToolRegistry
  ToolRegistry --> Tool
  TaskService --> CodexBackend
  TaskService --> LocalAgentBackend
  CodexBackend --> Sandbox
  LocalAgentBackend --> Sandbox
  TtsService --> PiperEngine
  ConversationPipeline --> LlmClient
  ConversationPipeline --> NotesService
  RetrievalService --> Embedder
  NotesService --> DriveService
  CalendarService --> SecretStore
  DriveService --> SecretStore
  RelayService --> ApiGateway
  TimelineService --> SessionService
  StreamIngest --> TimelineService
```

## 3. Sensing pipeline (whispy processors)

```mermaid
classDiagram
  direction LR
  class SensorAdapter {
    <<whispy>> +discover() +open() SensorHandle
  }
  class MmwhatRadarAdapter {
    +config: config_3rx_3m
  }
  class CsiSerialAdapter {
    +port
    +side: L|R
  }
  class PhoneStreamAdapter {
    +device_id
    +schema
  }
  class ClockMapper {
    +fit(src_ts, rx_ts)
    +to_common(ts)
    +uncertainty_ms
  }
  class RadarViews {
    +rd
    +ra
    +re
    +xy
    +snr
    +range_profile
  }
  class CsiLinkFeatures {
    +amp_var
    +doppler_frac
    +tv
    +energy_ratio
  }
  class Processor {
    <<whispy>> +meta
    +process(window) Prediction
  }
  class PresenceProcessor {
    +bundle: hier_late
    +threshold
    +calibrate()
  }
  class DirectionProcessor {
    +model
    +predict(csiL, csiR, ra) LMR
  }
  class RangeBandProcessor {
    +r_th_m
    +hysteresis_m
    +predict(range_profile, rd) NearFar
  }
  class ZoneComposer {
    +compose(presence, dir, band) ZoneObs
  }
  class HarProcessor {
    +model: per-device
    +window_s
    +predict(imu) Activity
  }
  class PostureProcessor {
    +predict(necklace_orient, watch_imu) Posture
  }
  class AttributionFuser {
    +attribute(zone_obs, people_ctx) Observation
  }
  class CalibrationJob {
    +run(session) Calibration
    +evaluate() Evaluation
  }
  class ObservationBus {
    +publish(obs)
    +subscribe(schema)
  }
  SensorAdapter <|-- MmwhatRadarAdapter
  SensorAdapter <|-- CsiSerialAdapter
  SensorAdapter <|-- PhoneStreamAdapter
  MmwhatRadarAdapter --> RadarViews
  CsiSerialAdapter --> CsiLinkFeatures
  Processor <|-- PresenceProcessor
  Processor <|-- DirectionProcessor
  Processor <|-- RangeBandProcessor
  Processor <|-- HarProcessor
  Processor <|-- PostureProcessor
  RadarViews --> PresenceProcessor
  CsiLinkFeatures --> PresenceProcessor
  CsiLinkFeatures --> DirectionProcessor
  RadarViews --> DirectionProcessor
  RadarViews --> RangeBandProcessor
  PresenceProcessor --> ZoneComposer
  DirectionProcessor --> ZoneComposer
  RangeBandProcessor --> ZoneComposer
  ZoneComposer --> AttributionFuser
  HarProcessor --> AttributionFuser
  PostureProcessor --> AttributionFuser
  AttributionFuser --> ObservationBus
  ClockMapper ..> CsiSerialAdapter
  ClockMapper ..> PhoneStreamAdapter
  CalibrationJob --> RangeBandProcessor
  CalibrationJob --> DirectionProcessor
```

## 4. Phone app (Thoth modules inside the omi fork)

```mermaid
classDiagram
  direction TB
  class Room1Endpoint {
    +resolve() Transport
    +state: lan|relay|offline
    +room_id
  }
  class Transport {
    <<interface>> +request(method, path, body) Response
    +stream(path) WS
  }
  class LanTransport {
    +base_url
    +pinned_fp
  }
  class RelayTransport {
    +firestore
    +room_pub
    +client_keys
    +seal()
    +open()
  }
  class BleControlTransport {
    +room1_conn
    +small_cmds_only
  }
  class Room1Commissioner {
    +discover()
    +spake2(code)
    +wifi_scan()
    +wifi_join()
    +claim()
  }
  class DeviceManager {
    +connections: Map
    +connect_all()
    +status() Stream
  }
  class DeviceConnection {
    <<omi>> +connect() +disconnect() +battery()
  }
  class OmiDeviceConnection {
    <<omi>> +audio()
    +button()
    +accel()
  }
  class PineTimeConnection {
    +imu()
    +notify(msg)
    +alarm(at)
    +cts_sync()
  }
  class PineBudsConnection {
    +events()
    +status()
    +control(op)
  }
  class GestureRouter {
    +bindings: Map
    +dispatch(device, gesture)
  }
  class RecordingController {
    +toggle(scope)
    +session_id?
  }
  class VoiceTurnController {
    +start() +stop()
    -state: idle|listening|processing|speaking
  }
  class SensorUplink {
    +enqueue(sample)
    +flush()
  }
  class Outbox {
    +sqlite
    +put(batch)
    +ack(ids)
    +pending()
  }
  class LocationService {
    +track()
    +geofences
    +visits()
  }
  class PhoneStateCollector {
    +battery
    +network
    +screen
    +calls
    +media
  }
  class TimelineRepository {
    +day(date) Items
    +live() Stream
    +correct()
  }
  class CalibrationWizard {
    +steps
    +progress
    +submit()
  }
  class TasksRepository {
    +list()
    +create()
    +outputs(task)
  }
  class NotesRepository {
    +tree()
    +open(path)
    +backlinks(path)
  }
  Room1Endpoint --> Transport
  Transport <|.. LanTransport
  Transport <|.. RelayTransport
  Transport <|.. BleControlTransport
  DeviceConnection <|-- OmiDeviceConnection
  DeviceConnection <|-- PineTimeConnection
  DeviceConnection <|-- PineBudsConnection
  DeviceManager --> DeviceConnection
  OmiDeviceConnection --> GestureRouter
  PineBudsConnection --> GestureRouter
  GestureRouter --> RecordingController
  GestureRouter --> VoiceTurnController
  OmiDeviceConnection --> SensorUplink
  PineTimeConnection --> SensorUplink
  LocationService --> SensorUplink
  PhoneStateCollector --> SensorUplink
  SensorUplink --> Outbox
  SensorUplink --> Room1Endpoint
  TimelineRepository --> Room1Endpoint
  CalibrationWizard --> Room1Endpoint
  TasksRepository --> Room1Endpoint
  NotesRepository --> Room1Endpoint
  Room1Commissioner --> BleControlTransport
```
