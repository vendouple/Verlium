export const state = {
  defaults: null,
  openCodeModels: [],
  whisperModels: [],
  transcriptionModelOptions: {},
  mcps: [],
  notebooks: [],
  notebook: null,
  activeSourceId: null,
  transcriptSearch: "",
  clarifiedDirty: false,
  clarifiedRevision: null,
  processSourceIds: null,
  scopePurpose: "chat",
  retranscriptionJobs: new Map(),
  clarificationJobs: new Map(),
  sourceType: "upload",
  socket: null,
  recordingStartedAt: 0,
  pausedStartedAt: 0,
  pausedDuration: 0,
  timer: null,
  recording: false,
  paused: false,
  stopping: false,
  indexTimer: null,
  whisperTimer: null,
  pendingFiles: [],
  temporaryChat: null,
  temporaryChats: new Map(),
  temporaryActive: new Map(),
  askRequests: new Map(),
  completedTurns: new Map(),
  drafts: new Map(),
  navigationVersion: 0,
  loadVersion: 0,
  chatVersion: 0,
  settingsOwner: null,
  settingsDirty: false,
  settingsRevision: 0,
  capture: null,
  workspace: null,
  workspaceNotebookId: "",
  workspaceRevision: null,
  workspaceDirty: false,
  workspaceSaveTimer: null,
  workspaceSaveTarget: null,
  workspaceSaving: false,
  libraryQuery: "",
  mobileWorkspaceTabId: "",
  chatScope: null,
  evidence: null,
  artifactViews: new Map(),
  artifactDetails: new Map(),
  artifactPollers: new Map(),
};

export function currentContext() {
  if (!state.notebook) return null;
  const chat = state.temporaryChat || state.notebook.active_chat;
  return { notebookId: state.notebook.id, sessionId: state.notebook.active_session_id,
    chatId: state.temporaryChat ? "temporary" : chat?.id,
    key: `${state.notebook.id}:${state.notebook.active_session_id}:${state.temporaryChat ? "temporary" : chat?.id || ""}` };
}

export function isCurrent(context, includeChat = false) {
  const current = currentContext();
  return Boolean(current && context && current.notebookId === context.notebookId
    && current.sessionId === context.sessionId
    && (!includeChat || current.chatId === context.chatId));
}
