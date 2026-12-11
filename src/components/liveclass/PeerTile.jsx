import { useEffect, useMemo, useRef } from "react";
import { selectIsPeerAudioEnabled, selectScreenShareByPeerID, selectVideoTrackByPeerID } from "@100mslive/hms-video-store";
import { hmsActions, useHmsStore } from "../../services/hms/hmsClient";
import { isBeRightBack } from "../../services/hms/classExtras";

function initials(name) {
  return String(name || "?").split(/\s+/).filter(Boolean).slice(0, 2).map((part) => part[0].toUpperCase()).join("") || "?";
}

function useAttachedVideo(track) {
  const videoRef = useRef(null);
  const trackId = track?.id;
  const enabled = Boolean(track?.enabled);
  useEffect(() => {
    const el = videoRef.current;
    if (!el || !trackId || !enabled) return undefined;
    hmsActions().attachVideo(trackId, el).catch(() => {});
    return () => { hmsActions().detachVideo(trackId, el).catch(() => {}); };
  }, [trackId, enabled]);
  return { videoRef, showVideo: Boolean(trackId) && enabled };
}

// One person's camera, or their initials when the camera is off.
export function PeerTile({ peer, className = "" }) {
  const videoSelector = useMemo(() => selectVideoTrackByPeerID(peer.id), [peer.id]);
  const audioSelector = useMemo(() => selectIsPeerAudioEnabled(peer.id), [peer.id]);
  const track = useHmsStore(videoSelector);
  const audioOn = useHmsStore(audioSelector);
  const { videoRef, showVideo } = useAttachedVideo(track);
  const label = peer.isLocal ? `${peer.name} (you)` : peer.name;

  return (
    <div className={`relative flex aspect-video items-center justify-center overflow-hidden rounded-2xl bg-[#1d2027] ${className}`}>
      <video
        ref={videoRef}
        autoPlay
        muted
        playsInline
        className={`h-full w-full object-cover ${peer.isLocal ? "-scale-x-100" : ""} ${showVideo ? "" : "hidden"}`}
      />
      {!showVideo && (
        <span className="flex h-16 w-16 items-center justify-center rounded-full bg-primary text-xl font-bold text-white sm:h-20 sm:w-20 sm:text-2xl">
          {initials(peer.name)}
        </span>
      )}
      {isBeRightBack(peer) && (
        <div className="absolute inset-0 flex flex-col items-center justify-center bg-black/70 text-white">
          <span className="text-3xl" aria-hidden="true">☕</span>
          <p className="mt-2 text-sm font-semibold">{peer.isLocal ? "You're away" : "Be right back"}</p>
        </div>
      )}
      <div className="absolute inset-x-2 bottom-2 flex items-center justify-between gap-2">
        <span className="truncate rounded-full bg-black/55 px-2.5 py-1 text-xs font-medium text-white">
          {label}
          {peer.roleName ? <span className="ml-1 text-white/60">· {peer.roleName}</span> : null}
        </span>
        <span className="flex shrink-0 items-center gap-1">
          {peer.isHandRaised && <span className="rounded-full bg-amber-400 px-2 py-1 text-xs" title="Hand raised" aria-label="Hand raised">✋</span>}
          {!audioOn && <span className="rounded-full bg-black/55 px-2 py-1 text-[11px] text-white" title="Muted">Muted</span>}
        </span>
      </div>
    </div>
  );
}

// A shared screen, shown large.
export function ScreenShareTile({ peer }) {
  const selector = useMemo(() => selectScreenShareByPeerID(peer.id), [peer.id]);
  const track = useHmsStore(selector);
  const { videoRef, showVideo } = useAttachedVideo(track);
  return (
    <div className="relative flex h-full min-h-[260px] w-full items-center justify-center overflow-hidden rounded-2xl bg-black">
      <video ref={videoRef} autoPlay muted playsInline className={`h-full w-full object-contain ${showVideo ? "" : "hidden"}`} />
      {!showVideo && <p className="text-sm text-white/60">Loading screen share…</p>}
      <span className="absolute left-3 top-3 rounded-full bg-black/60 px-3 py-1 text-xs font-medium text-white">
        {peer.isLocal ? "You are sharing your screen" : `${peer.name} is sharing their screen`}
      </span>
    </div>
  );
}
