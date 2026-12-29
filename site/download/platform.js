// A local hint only. The visitor may be downloading for another computer.
function serverPlatform({ userAgentData, userAgent = '', platform = '', maxTouchPoints = 0 }) {
  const os = userAgentData?.platform || '';
  const hints = [os, userAgent, platform].join(' ');
  if (userAgentData?.mobile || /Android|iPhone|iPad|iPod|Windows Phone|Silk\/|CrOS|Chrome OS|Fuchsia/i.test(hints)) {
    return null;
  }
  // iPadOS can request the desktop site with a Macintosh user agent.
  if (maxTouchPoints > 1 && /Mac/i.test(hints)) return null;
  for (const hint of [os, userAgent, platform]) {
    if (/^(Windows|Win32|Win64)|Windows NT/i.test(hint)) return 'windows';
    if (/^Mac|Macintosh|Mac OS X/i.test(hint)) return 'macos';
    if (/\bLinux\b/i.test(hint)) return 'docker';
  }
  return null;
}

const id = serverPlatform(navigator);
if (id) {
  const option = document.getElementById(id);
  option.classList.add('matched');
  option.querySelector('.detected').hidden = false;
}
