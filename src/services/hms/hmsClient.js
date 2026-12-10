// One 100ms client for the whole app, plus a React hook to read its store.
// @100mslive/react-sdk doesn't support React 19 yet, so this uses the core
// library (@100mslive/hms-video-store) with useSyncExternalStore.
import { useCallback, useSyncExternalStore } from "react";
import { HMSReactiveStore, selectIsConnectedToRoom } from "@100mslive/hms-video-store";

let instance = null;

function client() {
  if (!instance) {
    const reactive = new HMSReactiveStore();
    reactive.triggerOnSubscribe();
    instance = {
      store: reactive.getStore(),
      actions: reactive.getActions(),
      notifications: reactive.getNotifications(),
    };
  }
  return instance;
}

export function hmsActions() {
  return client().actions;
}

export function hmsNotifications() {
  return client().notifications;
}

// Selectors from @100mslive/hms-video-store are memoised, so the snapshot is
// stable between changes. Exception: selectPolls returns a new array on every
// read and loops React forever; use selectPollsMap and Object.values instead. Parameterised selectors (selectX(id)) must be
// memoised by the caller (useMemo) so the same selector is passed each render.
export function useHmsStore(selector) {
  const subscribe = useCallback((onChange) => client().store.subscribe(onChange, selector), [selector]);
  const getSnapshot = useCallback(() => client().store.getState(selector), [selector]);
  return useSyncExternalStore(subscribe, getSnapshot);
}

// Joins with a token from our live-class edge function (or a room code below).
// userId ties the 100ms peer to our user so a reconnect replaces the old tile.
// viewer: students watch and chat only, so camera and mic stay off (their
// 100ms role should also publish nothing; see docs/LIVE_CLASS_100MS.md).
// cameraOff: a host role that joins quietly (an admin dropping into a class).
export async function joinWithToken({ authToken, userName, viewer = false, cameraOff = false }) {
  await hmsActions().join({
    userName,
    authToken,
    settings: { isAudioMuted: true, isVideoMuted: viewer || cameraOff },
    rememberDeviceSelection: true,
  });
}

// Local testing without the edge function: a room code from the 100ms dashboard.
export async function joinWithRoomCode({ roomCode, userName, userId, viewer = false, cameraOff = false }) {
  const authToken = await hmsActions().getAuthTokenByRoomCode({ roomCode, userId: userId || undefined });
  await joinWithToken({ authToken, userName, viewer, cameraOff });
}

export async function leaveRoom() {
  if (!instance || !instance.store.getState(selectIsConnectedToRoom)) return;
  try { await instance.actions.leave(); } catch { /* already left */ }
}

// True while 100ms is recording the room (browser, server or HLS recording).
export function isRecording(state) {
  return Boolean(state?.browser?.running || state?.server?.running || state?.hls?.running);
}

// Turns 100ms errors into short messages for the page.
export function friendlyHmsError(error) {
  const text = `${error?.message || ""} ${error?.description || ""}`.toLowerCase();
  const code = error?.code;
  if (code === 3001 || code === 3011 || text.includes("permission") || text.includes("notallowed")) {
    return "Camera or microphone access was blocked. Allow it in your browser's site settings, then try again.";
  }
  if (text.includes("room code") || text.includes("invalid") || code === 401 || code === 403 || code === 404) {
    return "That room code didn't work. Check it in the 100ms dashboard and try again.";
  }
  if (text.includes("network") || text.includes("websocket") || text.includes("failed to fetch")) {
    return "Couldn't reach the class server. Check your connection and try again.";
  }
  return error?.message || "Something went wrong joining the class.";
}
