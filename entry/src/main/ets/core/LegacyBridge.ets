import {
  buildDeduplicatedThread,
  linkFeedThreads,
  PostData,
  ProfileData,
  QuotedData,
  ThreadData
} from './FeedModels';
import { BodyLinkRef } from './TextTokenizer';
import { Post, PostBodyLink, Profile, QuotedPost, Snapshot } from '../web/XPage';

function convertBodyLinks(links?: PostBodyLink[]): BodyLinkRef[] {
  if (!links || !links.length) return [];
  const out: BodyLinkRef[] = [];
  for (let i = 0; i < links.length; i++) {
    out.push(new BodyLinkRef(links[i].label, links[i].target));
  }
  return out;
}

function convertQuoted(q: QuotedPost | null): QuotedData | null {
  if (!q) return null;
  const out = new QuotedData();
  out.path = q.path || '';
  const idMatch = /\/status\/(\d{1,24})(?:\/|$)/.exec(out.path);
  out.id = idMatch ? idMatch[1] : '';
  out.handle = q.handle || '';
  out.name = q.name || '';
  out.avatar = q.avatar || '';
  out.time = q.time || '';
  out.body = q.body || '';
  out.bodyLinks = convertBodyLinks(q.bodyLinks);
  out.photo = q.photo || '';
  out.photos = q.photo ? [q.photo] : [];
  out.photoRatios = q.photo && q.ratio > 0 ? [q.ratio] : [];
  out.video = q.video;
  out.videoPoster = q.poster || '';
  out.videoRatio = q.ratio || 0;
  out.finalizeTokens();
  return out;
}

export function legacyPostToPostData(p: Post): PostData {
  const out = new PostData();
  out.id = p.id || '';
  out.replyToId = p.replyToId || '';
  out.handle = p.handle || '';
  out.name = p.name || '';
  out.avatar = p.avatar || '';
  out.verified = p.verified;
  out.time = p.time || '';
  const rawBody = p.body || '';
  const strippedBody = rawBody.replace(/[ \t\n]*(?:显示更多|顯示更多|Show more)$/i, '').trim();
  out.body = strippedBody;
  out.truncated = p.truncated === true || strippedBody.length < rawBody.trim().length;
  out.bodyLinks = convertBodyLinks(p.bodyLinks);
  out.translation = p.translation || '';
  out.translationLanguage = p.translationLanguage || '';
  out.sourceLanguage = p.sourceLanguage || '';
  out.articlePath = p.articlePath || '';
  out.articleTitle = p.articleTitle || '';
  out.articleCover = p.articleCover || '';
  out.photos = p.photos ? p.photos.slice() : [];
  out.photoRatios = p.photoRatios ? p.photoRatios.slice() : [];
  out.video = p.video;
  out.videoPoster = p.videoPoster || '';
  out.videoSources = p.videoSources ? p.videoSources.slice() : [];
  out.videoRatio = p.videoRatio || 0;
  out.videoDuration = p.videoDuration || '';
  out.videoDurationVerified = p.videoDurationVerified;
  out.quote = p.quote;
  out.quotedPost = convertQuoted(p.quotedPost);
  out.context = p.context || '';
  out.replies = p.replies || '';
  out.reposts = p.reposts || '';
  out.reposted = p.reposted;
  out.likes = p.likes || '';
  out.liked = p.liked;
  out.bookmarked = p.bookmarked;
  out.bookmarks = p.bookmarks || '';
  out.views = p.views || '';
  out.finalizeTokens();
  return out;
}

export function postDataToLegacyProfile(p: ProfileData): Profile {
  const out = new Profile();
  out.userId = p.userId;
  out.handle = p.handle;
  out.name = p.name;
  out.bio = p.bio;
  out.avatar = p.avatar;
  out.banner = p.banner;
  out.verified = p.verified;
  out.isFollowing = p.isFollowing;
  out.followedBy = p.followedBy;
  out.isMuting = p.isMuting;
  out.isBlocking = p.isBlocking;
  out.location = p.location;
  out.website = p.website;
  out.websiteUrl = p.websiteUrl;
  out.birthday = p.birthday;
  out.joined = p.joined;
  out.following = p.following;
  out.followers = p.followers;
  out.followersPath = p.followersPath || (p.handle ? '/' + p.handle + '/followers' : '');
  out.aboutPath = p.aboutPath || (p.handle ? '/' + p.handle + '/about' : '');
  out.editPath = p.editPath || '/settings/profile';
  out.tabs = p.tabs.slice();
  return out;
}

export function legacyProfileToProfileData(p: Profile | null): ProfileData | null {
  if (!p || !p.handle) return null;
  const out = new ProfileData();
  out.userId = p.userId || '';
  out.handle = p.handle;
  out.name = p.name;
  out.bio = p.bio;
  out.avatar = p.avatar;
  out.banner = p.banner;
  out.verified = p.verified;
  out.isFollowing = p.isFollowing === true;
  out.followedBy = p.followedBy === true;
  out.isMuting = p.isMuting === true;
  out.isBlocking = p.isBlocking === true;
  out.location = p.location;
  out.website = p.website;
  out.websiteUrl = p.websiteUrl;
  out.birthday = p.birthday;
  out.joined = p.joined;
  out.following = p.following;
  out.followers = p.followers;
  out.followersPath = p.followersPath || ('/' + p.handle + '/followers');
  out.aboutPath = p.aboutPath || ('/' + p.handle + '/about');
  out.editPath = p.editPath || '/settings/profile';
  out.tabs = p.tabs ? p.tabs.slice() : [];
  return out;
}

export function snapshotToFeedPosts(snapshot: Snapshot): PostData[] {
  const posts: PostData[] = [];
  for (let i = 0; i < snapshot.posts.length; i++) {
    posts.push(legacyPostToPostData(snapshot.posts[i]));
  }
  return linkFeedThreads(posts);
}

export function isHollowReplyPost(p: PostData): boolean {
  return !p.body && p.photos.length === 0 && !p.video && !p.quotedPost &&
    !p.articlePath && !p.avatar && !p.time;
}

export function snapshotToThread(focalId: string, snapshot: Snapshot, existing?: ThreadData | null): ThreadData {
  const all = snapshot.posts.map((p: Post) => legacyPostToPostData(p));
  const focalIdx = all.findIndex((p: PostData) => p.id === focalId);
  let focal: PostData | null = null;
  const ancestors: PostData[] = [];
  const replies: PostData[] = [];
  if (focalIdx >= 0) {
    focal = all[focalIdx];
    for (let i = 0; i < focalIdx; i++) {
      if (!isHollowReplyPost(all[i])) ancestors.push(all[i]);
    }
    for (let i = focalIdx + 1; i < all.length; i++) {
      if (!isHollowReplyPost(all[i])) replies.push(all[i]);
    }
  } else {
    for (let i = 0; i < all.length; i++) {
      if (!isHollowReplyPost(all[i])) replies.push(all[i]);
    }
  }
  return buildDeduplicatedThread(focalId, focal, ancestors, replies, new Map<string, string[]>(), existing);
}
