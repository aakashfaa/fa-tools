#!/usr/bin/env python3
"""
One-time cleanup before the first build that PULLS photos ships.

Until that build, deleting a photo on a phone never reached the server, so
replaced key-plan pins (an auto GPS snapshot followed by a hand-placed pin on
the same item) and a few unattached files were still in Supabase. Once phones
start downloading photos, those would reappear in reports and exports.

This script:
  1. downloads all 25 files into
     ~/Downloads/Deleted Old Pins and Images from FAA Tools Backup/
     with manifest.csv describing each one,
  2. verifies every download is a non-empty JPEG,
  3. ONLY THEN deletes the 16 stale key-plan rows and all 25 storage objects.

The Supabase SERVICE ROLE key is read from the clipboard (copy it from
Dashboard -> Project Settings -> API Keys) so it never appears in a terminal
transcript. Run:   python3 ios/scripts/backup-and-remove-stale-photos.py
Add --backup-only to skip step 3.
"""
import csv, json, os, subprocess, sys

URL = "https://gfopaidnirrtyvfmgqwi.supabase.co"
BUCKET = "field-report-assets"
OUT = os.path.expanduser("~/Downloads/Deleted Old Pins and Images from FAA Tools Backup")

# (photo_id or None, storage_path, created_at, project, report_no, item, kind)
FILES = [
 ("11ffe222-bdb8-4a63-a924-77e3df896962","549E727C-7C3A-4CB2-A561-9E72F0465B5C/A0EDC8A8-A6B4-473D-9D07-08918B6E74BA/11FFE222-BDB8-4A63-A924-77E3DF896962.jpg","2026-08-10 21:13","aakash prj",1,"(untitled)","replaced key plan"),
 ("74f4d63f-e464-4f02-b982-d0a08b6d9c70","D8FE497B-0F07-4F91-9910-28F7FF7E7E5C/9D876CA0-2A4E-4788-89BC-F891113D43A6/74F4D63F-E464-4F02-B982-D0A08B6D9C70.jpg","2026-08-10 21:26","Hchchc",1,"(untitled)","replaced key plan"),
 ("7cd4fe6d-9c76-451b-94cf-d1d62d147c4d","19C1C4CD-F2DD-46AA-A3DA-352DA05F57FF/8C31F2D5-E199-493C-A8AA-CD5F76588DC1/7CD4FE6D-9C76-451B-94CF-D1D62D147C4D.jpg","2026-08-10 19:43","Vgagsgs",1,"(untitled)","replaced key plan"),
 ("7df71c3d-4b16-476c-b213-6fe1a72946a8","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/BFCC4F79-955C-4790-B15F-8F3609F0BC1E/7DF71C3D-4B16-476C-B213-6FE1A72946A8.jpg","2026-09-02 14:19","Jones Library",3,"Electrical Service","replaced key plan"),
 ("81bb3cab-65c5-4c0e-b62d-598e87d63c18","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/404E5881-4294-4884-B095-5386CC50A031/81BB3CAB-65C5-4C0E-B62D-598E87D63C18.jpg","2026-09-17 14:47","Jones Library",4,"Inclusive Restroom Sight Line","replaced key plan"),
 ("84bf5412-029f-4a16-b13d-109ea1b4b516","059DE643-171C-4DD3-B4AE-DA9C67678BA5/D4B0C0C6-3F39-43D4-A36B-2ACD3EACCD2C/84BF5412-029F-4A16-B13D-109EA1B4B516.jpg","2026-08-10 20:33","Gfyvyc",1,"(untitled)","replaced key plan"),
 ("861b7329-a4b3-471f-a8ec-fba7bc983e7b","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/EE1A56A1-A714-48FA-89A0-C23DBE52871A/861B7329-A4B3-471F-A8EC-FBA7BC983E7B.jpg","2026-09-02 14:04","Jones Library",3,"(untitled)","replaced key plan"),
 ("b7e8f3ed-c6a2-4bb2-9da1-ec139cff5fed","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/E2C04C7F-2653-4DB1-A307-748E8F995BD5/B7E8F3ED-C6A2-4BB2-9DA1-EC139CFF5FED.jpg","2026-09-02 14:11","Jones Library",3,"Mock Up","replaced key plan"),
 ("bf58ef79-374c-436f-9eaf-17177fffa714","059DE643-171C-4DD3-B4AE-DA9C67678BA5/D4B0C0C6-3F39-43D4-A36B-2ACD3EACCD2C/BF58EF79-374C-436F-9EAF-17177FFFA714.jpg","2026-08-10 20:32","Gfyvyc",1,"(untitled)","replaced key plan"),
 ("c03acc79-1afe-4648-84cf-fd43a285540f","8DA01F69-D994-4C5C-95D7-81B7F967ED11/D40778C5-66D6-4FF4-9819-AACD992F5946/C03ACC79-1AFE-4648-84CF-FD43A285540F.jpg","2026-08-10 20:53","Tfgvgv",1,"(untitled)","replaced key plan"),
 ("c1490a29-41d4-4936-93ed-d93adf0b2527","D8FE497B-0F07-4F91-9910-28F7FF7E7E5C/2313030A-CCDB-41A9-8FCA-3FCBDFDD5E25/C1490A29-41D4-4936-93ED-D93ADF0B2527.jpg","2026-08-11 20:28","Hchchc",1,"(untitled)","replaced key plan"),
 ("dc594a45-a8e8-44cc-a744-afedd3206f97","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/B2BC0DBB-06B7-4CD0-B69D-D6291D71CEE0/DC594A45-A8E8-44CC-A744-AFEDD3206F97.jpg","2026-09-02 14:14","Jones Library",3,"Chimney Cap","replaced key plan"),
 ("e37b1eb6-850c-4435-aedf-5d6bf710413f","059DE643-171C-4DD3-B4AE-DA9C67678BA5/D4B0C0C6-3F39-43D4-A36B-2ACD3EACCD2C/E37B1EB6-850C-4435-AEDF-5D6BF710413F.jpg","2026-08-10 20:32","Gfyvyc",1,"(untitled)","replaced key plan"),
 ("e905e4ce-1fd6-44ad-9cac-fa19de792274","8DA01F69-D994-4C5C-95D7-81B7F967ED11/D2335F3B-16D5-4D96-A8B4-FDC45974B28F/E905E4CE-1FD6-44AD-9CAC-FA19DE792274.jpg","2026-08-10 20:53","Tfgvgv",1,"(untitled)","replaced key plan"),
 ("ed89a558-a6f2-43d5-aa79-d0902f7670dd","E52ABDC1-03B3-4C13-8AC0-670977699D9C/C89FAE95-0C46-42A1-B5C9-9C0B4FD2A0AC/ED89A558-A6F2-43D5-AA79-D0902F7670DD.jpg","2026-08-21 17:58","test project",1,"(untitled)","replaced key plan"),
 ("f7c2b77c-5bfc-44a5-aa9c-afa57ba7ee0c","D8B059E3-2D89-4DC8-BE9D-4F32EB9E7F88/AD0EB045-C3C0-4EA3-BFAA-513C72222DD1/F7C2B77C-5BFC-44A5-AA9C-AFA57BA7EE0C.jpg","2026-08-12 13:22","Jones Library",1,"(untitled)","replaced key plan"),
 (None,"68730F3D-CA83-446A-A0C0-82FBC49BA78D/64D9BF35-5DC1-4751-A33C-1002F963BB75-line-item-photo.jpg","2026-05-04 04:05","","","","unattached file"),
 (None,"9EC09F05-8910-40F2-A77F-FADA47738FD4/0213F2C8-B944-4B58-8883-D24822985FD5/AFEBC58E-15E3-445D-A8DE-EF2438FD9E57.jpg","2026-10-01 20:41","","","","unattached file"),
 (None,"9C429745-7053-4F6C-91CC-4CD0FD2B0359/6A937C0C-92F3-4EBA-BF9B-E7C4260419D8/42B11CC6-A9B8-46D0-871C-E3A704BFB583.jpg","2026-08-05 18:04","","","","unattached file"),
 (None,"9C429745-7053-4F6C-91CC-4CD0FD2B0359/BAE1F6A0-843E-4C6A-A7D5-2203277C7C46/6E96C7D4-C862-4AE0-9FF3-276407B35307.jpg","2026-08-05 18:00","","","","unattached file"),
 (None,"9C429745-7053-4F6C-91CC-4CD0FD2B0359/BAE1F6A0-843E-4C6A-A7D5-2203277C7C46/0B004BA1-65FB-403E-B82D-340625B42B4D.jpg","2026-08-05 17:58","","","","unattached file"),
 (None,"9C429745-7053-4F6C-91CC-4CD0FD2B0359/BAE1F6A0-843E-4C6A-A7D5-2203277C7C46/55C67ED7-A84A-4946-B594-C054D48DFFC4.jpg","2026-08-05 17:58","","","","unattached file"),
 (None,"00B5990B-69F2-489F-9ED1-0372768142D7/EBC28E4A-837C-4B59-94FE-EF8C1917336F-line-item-photo.jpg","2026-05-04 13:59","","","","unattached file"),
 (None,"A5FF125A-E15E-4A3E-8AFE-0E838D86720A/F7DEEE93-7DC0-4B04-9965-85C5EC442BBE-line-item-photo.jpg","2026-04-30 20:09","","","","unattached file"),
 (None,"00B5990B-69F2-489F-9ED1-0372768142D7/BCB15FC9-D3FA-402E-8C19-A3F0266D88BC-line-item-photo.jpg","2026-05-04 14:08","","","","unattached file"),
]

def curl(args):
    r = subprocess.run(["curl", "-sS", "-w", "\n%{http_code}"] + args, capture_output=True)
    body, _, code = r.stdout.rpartition(b"\n")
    return int(code or 0), body

def main():
    backup_only = "--backup-only" in sys.argv
    key = subprocess.run(["pbpaste"], capture_output=True, text=True).stdout.strip()
    if not key or " " in key or len(key) < 30:
        sys.exit("!! Copy the service role key to the clipboard first (Dashboard -> Project Settings -> API Keys).")
    auth = ["-H", f"apikey: {key}", "-H", f"Authorization: Bearer {key}"]

    os.makedirs(OUT, exist_ok=True)
    rows, ok = [], True
    for i, (pid, path, created, project, report, item, kind) in enumerate(FILES, 1):
        safe = lambda s: "".join(c if c.isalnum() or c in " -_." else "_" for c in str(s)).strip()
        label = f"{project} - Report {report} - {item}" if project else "unattached"
        fname = f"{i:02d} - {kind} - {safe(label)} - {created[:10]}.jpg"
        dest = os.path.join(OUT, fname)
        code, data = curl(auth + [f"{URL}/storage/v1/object/{BUCKET}/{path}"])
        good = code == 200 and len(data) > 1000 and data[:2] == b"\xff\xd8"
        if good:
            with open(dest, "wb") as f: f.write(data)
        else:
            ok = False
            print(f"!! download failed ({code}): {path}")
        rows.append([fname if good else "(FAILED)", kind, project, report, item, created, pid or "", path])
        print(f"{'ok ' if good else 'ERR'} {i:02d}/{len(FILES)} {fname}")

    with open(os.path.join(OUT, "manifest.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["file", "kind", "project", "report", "item", "created_utc", "photo_row_id", "storage_path"])
        w.writerows(rows)
    print(f"\nBackup written to: {OUT}")

    if not ok:
        sys.exit("!! Not every file downloaded - NOTHING was deleted. Fix and re-run.")
    if backup_only:
        print("--backup-only: nothing deleted."); return

    ids = [r[0] for r in FILES if r[0]]
    code, body = curl(auth + ["-X", "DELETE", "-H", "Prefer: return=representation",
                              f"{URL}/rest/v1/field_report_item_photos?id=in.({','.join(ids)})"])
    deleted_rows = len(json.loads(body)) if code < 300 and body.startswith(b"[") else -1
    print(f"photo rows deleted: {deleted_rows} (expected {len(ids)}), HTTP {code}")
    code, body = curl(auth + ["-X", "DELETE", "-H", "Content-Type: application/json",
                              "--data-binary", json.dumps({"prefixes": [r[1] for r in FILES]}),
                              f"{URL}/storage/v1/object/{BUCKET}"])
    removed = len(json.loads(body)) if code < 300 and body.startswith(b"[") else -1
    print(f"storage files removed: {removed} (expected {len(FILES)}), HTTP {code}")
    print("Done. You can now clear the clipboard.")

if __name__ == "__main__":
    main()
