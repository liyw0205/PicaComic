# Custom Comic Sources

[简体中文](comic_source.md) | English

[Project overview](../README.en.md)

## Introduction

Since v3.0.0, the app supports custom comic sources. Sources provide their
configuration through JavaScript, executed by the QuickJS engine.

The custom source system was substantially redesigned in v3.1.0.

## Writing a Custom Comic Source

Download the [template](https://github.com/wgh136/pica_configs/blob/master/template.js).

The template includes detailed comments describing the source configuration.

### Chapter Comments

The source parser and reader chapter panel support two independent optional
functions. The current chapter's comments entry appears only when chapter
comment loading is supported. Without chapter comment submission support,
comments are read-only; the ordinary submission API is not used as a fallback.
Missing or non-function declarations are treated as unsupported. Existing
`comic.loadComments(id, subId, page, replyTo)` and `comic.sendComment(...)`
retain their meaning; an ordinary subId is not reinterpreted as a chapter ID.

| Function | Parameters and Return Value |
| --- | --- |
| `comic.loadChapterComments(comicId, epId, page, replyTo)` | Comic ID, stable chapter ID, page number starting at 1, and nullable reply ID; returns `{ comments: [...], maxPage: 3 }`. Omit `maxPage` when the total page count is unknown. |
| `comic.sendChapterComment(comicId, epId, content, replyTo)` | Comic ID, stable chapter ID, non-blank content, and nullable reply ID; normal completion or `true` means success. Explicit `false` or a thrown error means failure. |

Each comment must include a string `content`. Optional fields are strings
`userName`, `avatar`, and `time`, a non-negative integer `replyCount`, and a
string or integer `id`. `comments: []` is a valid empty result; `maxPage: 0`
is only valid for empty results. A missing comments list or invalid structure
is not a successful empty page. Throw errors on failure instead of converting
network errors into empty comments.

Calls are bound to the source instance declaring the capability. Removing the
source or replacing it under the same key invalidates old calls. `epId` uses
the stable key in the current chapter map, unaffected by chapter titles or
reversed display order. Replies remain scoped to the comic and chapter;
missing or blank comment IDs do not expose reply threads.

## API

All APIs are defined in this project's `/assets/init.js`.

### Networking

Send HTTP requests and retrieve or modify cookies.

The app handles cookies in network requests automatically. Use the methods on
`Network` to retrieve and modify them.

For HTTP requests:

`data` accepts any type.

Responses use the following structure. The type of `body` depends on the method:
`fetchBytes` returns an `ArrayBuffer`; other methods return a string.
```
{
      "status": number,
      "headers": Object,
      "body": string | ArrayBuffer,
      "error": string?,
      "errorType": string?,
}
```

`errorType` is an additive diagnostic field. Existing sources may continue to
check `error`; new sources can use one of `cancelled`, `timeout`, `connection`,
`tls`, `authentication`, `rateLimited`, `server`, `client`,
`responseTooLarge`, `circuitOpen`, `parse`, or `unknown`. Requests from the
same source/host share a bounded concurrency budget, minimum interval,
idempotent GET/HEAD retry, response-size limit, and circuit breaker. A source
must treat `circuitOpen` and `rateLimited` as retryable later rather than
spinning in a tight loop; POST/PUT/PATCH/DELETE are never replayed by the
transport.

```js
let Network = {
    /**
     * Sends an HTTP request.
     * @param {string} method - The HTTP method (e.g., GET, POST, PUT, PATCH, DELETE).
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<ArrayBuffer>} The response from the request.
     */
    async fetchBytes(method, url, headers, data) {...},

    /**
     * Sends an HTTP request.
     * @param {string} method - The HTTP method (e.g., GET, POST, PUT, PATCH, DELETE).
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async sendRequest(method, url, headers, data) {...},

    /**
     * Sends an HTTP GET request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async get(url, headers) {...},

    /**
     * Sends an HTTP POST request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async post(url, headers, data) {...},

    /**
     * Sends an HTTP PUT request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async put(url, headers, data) {...},

    /**
     * Sends an HTTP PATCH request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @param data - The data to send with the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async patch(url, headers, data) {...},

    /**
     * Sends an HTTP DELETE request.
     * @param {string} url - The URL to send the request to.
     * @param {Object} headers - The headers to include in the request.
     * @returns {Promise<Object>} The response from the request.
     */
    async delete(url, headers) {...},

    /**
     * Sets cookies for a specific URL.
     * @param {string} url - The URL to set the cookies for.
     * @param {Cookie[]} cookies - The cookies to set.
     */
    setCookies(url, cookies) {...},

    /**
     * Retrieves cookies for a specific URL.
     * @param {string} url - The URL to get the cookies from.
     * @returns {Promise<Cookie[]>} The cookies for the given URL.
     */
    getCookies(url) {...},

    /**
     * Deletes cookies for a specific URL.
     * @param {string} url - The URL to delete the cookies from.
     */
    deleteCookies(url) {...},
};
```

### Data Processing

These methods provide encoding, decoding, hashing, and decryption.

```js
/// encode, decode, hash, decrypt
let Convert = {
    /**
     * @param {ArrayBuffer} value
     * @returns {string}
     */
    encodeBase64: (value) => {...},

    /**
     * @param {string} value
     * @returns {ArrayBuffer}
     */
    decodeBase64: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    md5: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha1: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha256: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @returns {ArrayBuffer}
     */
    sha512: (value) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptAesEcb: (value, key) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {ArrayBuffer} iv
     * @returns {ArrayBuffer}
     */
    decryptAesCbc: (value, key, iv) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesCfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @param {number} blockSize
     * @returns {ArrayBuffer}
     */
    decryptAesOfb: (value, key, blockSize) => {...},

    /**
     * @param {ArrayBuffer} value
     * @param {ArrayBuffer} key
     * @returns {ArrayBuffer}
     */
    decryptRsa: (value, key) => {...}
}
```

### HTML Parsing

Parse HTML through the Dart bridge.

```js
/**
 * HtmlDocument class for parsing HTML and querying elements.
 */
class HtmlDocument {
    static _key = 0;

    key = 0;

    /**
     * Constructor for HtmlDocument.
     * @param {string} html - The HTML string to parse.
     */
    constructor(html) {...}

    /**
     * Query a single element from the HTML document.
     * @param {string} query - The query string.
     * @returns {HtmlDom} The first matching element.
     */
    querySelector(query) {...}

    /**
     * Query all matching elements from the HTML document.
     * @param {string} query - The query string.
     * @returns {HtmlDom[]} An array of matching elements.
     */
    querySelectorAll(query) {...}
}

/**
 * HtmlDom class for interacting with HTML elements.
 */
class HtmlDom {
    key = 0;

    /**
     * Constructor for HtmlDom.
     * @param {number} k - The key of the element.
     */
    constructor(k) {
        this.key = k;
    }

    /**
     * Get the text content of the element.
     * @returns {string} The text content.
     */
    get text() {...}

    /**
     * Get the attributes of the element.
     * @returns {Object} The attributes.
     */
    get attributes() {...}

    /**
     * Query a single element from the current element.
     * @param {string} query - The query string.
     * @returns {HtmlDom} The first matching element.
     */
    querySelector(query) {...}

    /**
     * Query all matching elements from the current element.
     * @param {string} query - The query string.
     * @returns {HtmlDom[]} An array of matching elements.
     */
    querySelectorAll(query) {...}

    /**
     * Get the children of the current element.
     * @returns {HtmlDom[]} An array of child elements.
     */
    get children() {...}
}
```

### Logging

Use the following methods to send log data to Dart. Logs appear under
`Settings-App-Logs` and are also printed to the console in debug mode.

```js
function log(level, title, content) {...}

let console = {
    log: (content) => {
        log('info', 'JS Console', content)
    },
    warn: (content) => {
        log('warning', 'JS Console', content)
    },
    error: (content) => {
        log('error', 'JS Console', content)
    },
};
```
