# User Instruction Memory

This file records user instructions, preferences, and teachings for reference in future interactions.

## Format

### User Instruction Entry
User instruction entries should follow this format:

[User Instruction Summary]
- Date: [YYYY-MM-DD]
- Context: [Mentioned scenario or time]
- Instructions:
  - [Content of user teaching or instruction, described line by line]

## Entries

[User Instruction]
- Date: 2026-11-27
- Context: 在 feat/fly-danmu-image-animated 分支重置基线、丢弃 CI 文件并提交远程时，用户给出全局要求
- Category: Workflow & Collaboration
- Instructions:
  - 在非 master 分支上提交时，不要提交 CI 文件（.github/workflows/ 下的工作流文件，如 my-test-build.yml、my_sync_upstream.yml）
  - 非 master 分支的提交仅包含特性文件（本次为 apps/pure_live 特性代码与配套文档）
  - 提交/推送前核对暂存区，确保 CI 文件未被纳入（若被 git add 一并暂存，需 git rm --cached 移出后再提交）
