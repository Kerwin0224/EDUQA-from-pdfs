#!/usr/bin/env python3
"""Upload files to MinerU presigned URLs using requests library."""
import sys
import requests

def upload_file(file_path, presigned_url):
    """Upload a file to a presigned URL.

    Args:
        file_path: Local path to the file
        presigned_url: Presigned URL from MinerU API

    Returns:
        HTTP status code
    """
    try:
        with open(file_path, 'rb') as f:
            # No Content-Type header - OSS presigned URLs handle this
            response = requests.put(presigned_url, data=f)
            return response.status_code
    except Exception as e:
        print(f"Upload error: {e}", file=sys.stderr)
        return 0

if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("Usage: mineru_upload.py <file_path> <presigned_url>", file=sys.stderr)
        sys.exit(1)

    file_path = sys.argv[1]
    presigned_url = sys.argv[2]

    status_code = upload_file(file_path, presigned_url)
    print(status_code)
    sys.exit(0 if status_code == 200 else 1)
